"""访问门禁（可选）：给公网临时分享加一道"自己说了算"的密码。

为什么不用 Cloudflare Access 的邮箱验证码：它要跨域往返取 cookie，
在微信/QQ 内置浏览器里常被拦掉，表现为"打不开登录页/登录后又弹回来"。
这里的门禁是**同源 cookie**，任何浏览器都能过。

启用方式：设置环境变量 ``GATE_PASSWORD``（留空 = 不启用，行为与原来完全一致）。

设计要点：
* 只放行门禁页、健康检查；其余路径（含静态资源）一律要求通过；
* 密码用 ``secrets.compare_digest`` 比较，不是明文 cookie；
* cookie 里存的是 HMAC 摘要，改 cookie 无法伪造（除非泄露 GATE_SECRET）；
* 页面请求被拦时 303 跳登录页，接口请求被拦时回 401 JSON，前端不会拿到半截 HTML；
* 连续输错会短暂锁定，避免公网被字典刷。
"""

from __future__ import annotations

import hashlib
import hmac
import html
import os
import secrets
import time
from urllib.parse import quote

from starlette.middleware.base import BaseHTTPMiddleware
from starlette.requests import Request
from starlette.responses import JSONResponse, RedirectResponse, Response

COOKIE_NAME = "schedule_gate"
COOKIE_MAX_AGE = 7 * 24 * 3600
GATE_PATH = "/__gate"

# 放行路径：健康检查 + 门禁自身（其余全部拦截）
_PUBLIC_PATHS = {"/api/health", GATE_PATH, "/__gate/logout", "/favicon.ico"}

# 简单的失败计数（进程内存级，够单实例演示用）
_FAIL_LIMIT = 5
_FAIL_WINDOW = 300
_FAILS: dict[str, list[float]] = {}


def _secret() -> str:
    """cookie 签名密钥；没配 GATE_SECRET 就用密码派生，保证重启后仍可校验。"""
    configured = os.getenv("GATE_SECRET", "").strip()
    if configured:
        return configured
    return "gate:" + (os.getenv("GATE_PASSWORD", "") or "")


def _token() -> str:
    """cookie 的值：HMAC(secret, 'ok')，与密码本身无关（改密码即全部失效）。"""
    return hmac.new(_secret().encode(), b"ok", hashlib.sha256).hexdigest()


def gate_enabled() -> bool:
    return bool(os.getenv("GATE_PASSWORD", "").strip())


def check_password(candidate: str) -> bool:
    expected = os.getenv("GATE_PASSWORD", "")
    if not expected:
        return True
    return secrets.compare_digest(candidate, expected)


def is_authenticated(request: Request) -> bool:
    value = request.cookies.get(COOKIE_NAME, "")
    return bool(value) and secrets.compare_digest(value, _token())


def safe_next(target: str | None) -> str:
    """只接受站内相对路径，挡住 ``//evil.com`` 这类开放重定向。"""
    if not target or not target.startswith("/") or target.startswith("//"):
        return "/"
    if target.startswith(GATE_PATH):
        return "/"
    return target


def _locked(ip: str) -> bool:
    now = time.time()
    stamps = [t for t in _FAILS.get(ip, []) if now - t < _FAIL_WINDOW]
    _FAILS[ip] = stamps
    return len(stamps) >= _FAIL_LIMIT


def _record_failure(ip: str) -> None:
    _FAILS.setdefault(ip, []).append(time.time())


def _page(next_path: str, error: str = "") -> Response:
    """登录页。样式内联，不依赖任何被门禁挡住的静态资源。"""
    error_html = f'<p class="err">{html.escape(error)}</p>' if error else ""
    body = f"""<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>需要访问密码</title>
<style>
  *{{box-sizing:border-box}}
  body{{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
       background:#f4f6fb;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","Microsoft YaHei",sans-serif;color:#1f2937}}
  .card{{width:min(360px,92vw);background:#fff;border-radius:14px;padding:26px 24px;box-shadow:0 10px 30px rgba(15,23,42,.08)}}
  h1{{margin:0 0 6px;font-size:17px}}
  p.hint{{margin:0 0 16px;color:#64748b;font-size:13px;line-height:1.6}}
  input{{width:100%;padding:11px 12px;border:1px solid #dbe2ef;border-radius:9px;font-size:15px}}
  button{{width:100%;margin-top:12px;padding:11px;border:0;border-radius:9px;background:#3b6cf6;color:#fff;font-size:15px}}
  .err{{margin:10px 0 0;color:#b91c1c;font-size:13px}}
</style></head>
<body><div class="card">
  <h1>日程演示站</h1>
  <p class="hint">这是临时分享的演示站，需要访问密码才能进入。</p>
  <form method="post" action="{GATE_PATH}">
    <input type="password" name="password" placeholder="访问密码" autocomplete="current-password" autofocus>
    <input type="hidden" name="next" value="{html.escape(next_path)}">
    <button type="submit">进入</button>
  </form>
  {error_html}
</div></body></html>"""
    return Response(body, media_type="text/html; charset=utf-8", status_code=200 if not error else 401)


class GateMiddleware(BaseHTTPMiddleware):
    """未通过门禁的请求：页面跳登录页，接口回 401 JSON。"""

    async def dispatch(self, request: Request, call_next):
        if not gate_enabled():
            return await call_next(request)

        path = request.url.path
        real_ip = (request.client.host if request.client else "unknown") or "unknown"

        if path in _PUBLIC_PATHS and path != GATE_PATH:
            return await call_next(request)

        if path == GATE_PATH:
            return await self._handle_gate(request, real_ip)

        if is_authenticated(request):
            return await call_next(request)

        if path.startswith("/api"):
            return JSONResponse({"detail": "需要访问密码"}, status_code=401)
        return RedirectResponse(f"{GATE_PATH}?next={quote(str(request.url.path))}", status_code=303)

    async def _handle_gate(self, request: Request, ip: str) -> Response:
        if request.method == "GET":
            if is_authenticated(request):
                return RedirectResponse(safe_next(request.query_params.get("next")), status_code=303)
            return _page(safe_next(request.query_params.get("next")))

        if request.method != "POST":
            return JSONResponse({"detail": "方法不支持"}, status_code=405)

        if _locked(ip):
            return _page("/", "尝试次数过多，请 5 分钟后再试")

        form = await request.form()
        password = str(form.get("password") or "")
        target = safe_next(str(form.get("next") or ""))

        if not check_password(password):
            _record_failure(ip)
            return _page(target, "密码不正确")

        _FAILS.pop(ip, None)
        response = RedirectResponse(target, status_code=303)
        response.set_cookie(
            COOKIE_NAME,
            _token(),
            max_age=COOKIE_MAX_AGE,
            httponly=True,
            samesite="lax",
            # 隧道是 https，本地调试是 http；不写 Secure 以便两种情况都能用
            secure=False,
            path="/",
        )
        return response