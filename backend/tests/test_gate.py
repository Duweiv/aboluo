"""访问门禁测试（GATE_PASSWORD 启用时的行为）。

门禁是"临时分享"用的第二道锁：密码对才放行，页面请求跳登录页、接口请求回 401。
这里单独构造一个挂了 GateMiddleware 的小应用来测，不依赖全局 settings 缓存。
"""

from __future__ import annotations

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app import gate


@pytest.fixture()
def gated_client(monkeypatch):
    """启用密码门禁的独立应用。"""
    monkeypatch.setenv("GATE_PASSWORD", "secret-2026")
    monkeypatch.delenv("GATE_SECRET", raising=False)
    gate._FAILS.clear()

    app = FastAPI()
    app.add_middleware(gate.GateMiddleware)

    @app.get("/")
    def index():
        return {"page": "home"}

    @app.get("/api/schedules")
    def schedules():
        return {"total": 0}

    @app.get("/api/health")
    def health():
        return {"status": "ok"}

    with TestClient(app) as client:
        yield client

    gate._FAILS.clear()


def test_page_redirects_to_gate(gated_client: TestClient) -> None:
    resp = gated_client.get("/", follow_redirects=False)
    assert resp.status_code == 303
    assert resp.headers["location"].startswith("/__gate")


def test_api_returns_401_json(gated_client: TestClient) -> None:
    resp = gated_client.get("/api/schedules")
    assert resp.status_code == 401
    assert resp.json() == {"detail": "需要访问密码"}


def test_health_is_public(gated_client: TestClient) -> None:
    assert gated_client.get("/api/health").json() == {"status": "ok"}


def test_wrong_password_rejected(gated_client: TestClient) -> None:
    resp = gated_client.post("/__gate", data={"password": "nope", "next": "/"}, follow_redirects=False)
    assert resp.status_code == 401
    assert "密码不正确" in resp.text
    assert gate.COOKIE_NAME not in resp.cookies


def test_correct_password_sets_cookie_and_allows_access(gated_client: TestClient) -> None:
    resp = gated_client.post("/__gate", data={"password": "secret-2026", "next": "/"}, follow_redirects=False)
    assert resp.status_code == 303
    assert resp.headers["location"] == "/"
    assert gated_client.get("/").json() == {"page": "home"}
    assert gated_client.get("/api/schedules").json() == {"total": 0}


def test_forged_cookie_rejected(gated_client: TestClient) -> None:
    gated_client.cookies.set(gate.COOKIE_NAME, "forged-value")
    assert gated_client.get("/api/schedules").status_code == 401


def test_open_redirect_blocked(gated_client: TestClient) -> None:
    """next 只接受站内相对路径，避免被当成跳板。"""
    assert gate.safe_next("https://evil.com") == "/"
    assert gate.safe_next("//evil.com") == "/"
    assert gate.safe_next("/__gate?next=/") == "/"
    assert gate.safe_next("/api/schedules") == "/api/schedules"
    assert gate.safe_next(None) == "/"

    resp = gated_client.post(
        "/__gate", data={"password": "secret-2026", "next": "//evil.com"}, follow_redirects=False
    )
    assert resp.headers["location"] == "/"


def test_brute_force_locked_after_repeated_failures(gated_client: TestClient) -> None:
    for _ in range(5):
        gated_client.post("/__gate", data={"password": "wrong", "next": "/"})
    resp = gated_client.post("/__gate", data={"password": "secret-2026", "next": "/"}, follow_redirects=False)
    assert resp.status_code == 401
    assert "尝试次数过多" in resp.text


def test_disabled_when_password_empty(monkeypatch) -> None:
    monkeypatch.delenv("GATE_PASSWORD", raising=False)
    assert gate.gate_enabled() is False

    app = FastAPI()
    app.add_middleware(gate.GateMiddleware)

    @app.get("/api/schedules")
    def schedules():
        return {"total": 1}

    with TestClient(app) as client:
        assert client.get("/api/schedules").json() == {"total": 1}