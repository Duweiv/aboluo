"""给手机 App 用的「能力地址」网关。

为什么需要它：
App 走的是原生 HTTP，拿不到浏览器里那道访问密码门禁的 cookie（门禁会把它拦成 401）；
而手机又不一定和电脑在同一个 Wi-Fi，局域网 IP 也可能被防火墙挡住。

做法：起一个极小的反向代理，只有把随机密钥写在路径里才能穿透，
例如 https://xxx.trycloudflare.com/<secret>/api/... 转发到 http://127.0.0.1:8000/api/...
没有密钥的请求一律 404，看上去就像这个站点不存在。

用法：
    python tools/app_gateway.py --port 8020 --upstream http://127.0.0.1:8000

密钥来源：环境变量 APP_GATEWAY_SECRET，或启动时随机生成并打印。
"""

from __future__ import annotations

import argparse
import os
import secrets
import sys

import httpx
import uvicorn
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, Response

# 这些头部由 httpx/uvicorn 自己管，转发会出错
_HOP_HEADERS = {
    "host",
    "content-length",
    "connection",
    "keep-alive",
    "transfer-encoding",
    "accept-encoding",
    "upgrade",
}

_METHODS = ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"]


def create_app(upstream: str, secret: str) -> FastAPI:
    app = FastAPI(title="app gateway", docs_url=None, redoc_url=None, openapi_url=None)

    async def forward(request: Request, rest: str) -> Response:
        url = f"{upstream.rstrip('/')}/{rest.lstrip('/')}"
        if request.url.query:
            url += f"?{request.url.query}"
        headers = {k: v for k, v in request.headers.items() if k.lower() not in _HOP_HEADERS}
        body = await request.body()
        async with httpx.AsyncClient(timeout=120.0, follow_redirects=False) as client:
            upstream_response = await client.request(request.method, url, headers=headers, content=body)
        out_headers = {
            k: v
            for k, v in upstream_response.headers.items()
            if k.lower() not in {"content-length", "content-encoding", "transfer-encoding", "connection"}
        }
        return Response(
            content=upstream_response.content,
            status_code=upstream_response.status_code,
            headers=out_headers,
            media_type=upstream_response.headers.get("content-type"),
        )

    @app.api_route("/{path:path}", methods=_METHODS)
    async def gateway(request: Request, path: str) -> Response:
        if path == secret:
            rest = ""
        elif path.startswith(secret + "/"):
            rest = path[len(secret) + 1 :]
        else:
            # 没有密钥：伪装成普通的 404，不暴露这里是代理
            return JSONResponse({"detail": "Not Found"}, status_code=404)
        return await forward(request, rest)

    return app


def main() -> int:
    parser = argparse.ArgumentParser(description="App 访问网关")
    parser.add_argument("--port", type=int, default=8020)
    parser.add_argument("--upstream", default="http://127.0.0.1:8000")
    parser.add_argument("--secret", default=os.environ.get("APP_GATEWAY_SECRET", ""))
    args = parser.parse_args()

    secret = args.secret or secrets.token_urlsafe(15).replace("_", "").replace("-", "")[:20]
    print(f"[gateway] 上游 {args.upstream}")
    print(f"[gateway] 监听 127.0.0.1:{args.port}")
    print(f"[gateway] 能力密钥 {secret}")
    print(f"[gateway] App 后端地址应填：http://127.0.0.1:{args.port}/{secret}（外网用隧道域名替换主机部分）")
    sys.stdout.flush()

    uvicorn.run(create_app(args.upstream, secret), host="127.0.0.1", port=args.port, log_level="warning")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())