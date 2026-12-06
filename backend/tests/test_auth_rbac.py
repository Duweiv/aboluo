"""账号、会话与角色权限（RBAC）的接口测试。

覆盖点：
* 登录成功/失败（失败文案统一，防账号枚举）；
* 无令牌 401、无效令牌 401、普通用户访问管理接口 403；
* 403 响应体不含多余信息，也不泄露资源是否存在；
* 管理员可以管理账号；不能改自己的角色/禁用自己/删除自己；
* 登录后数据范围以账号为准，伪造 X-Owner-Key 无效；
* 改密码或禁用后旧令牌立即失效；连续失败会触发 429。
"""

from __future__ import annotations

from datetime import timedelta

import pytest
from fastapi.testclient import TestClient

from app.database import SessionLocal
from app.main import app
from app.models import AuthSession, User
from app.services import auth as auth_service

ADMIN_PASS = "Admin-2026-pass"
USER_PASS = "User-2026-pass"


def _make_user(username: str, role: str = auth_service.ROLE_USER, password: str = USER_PASS) -> User:
    with SessionLocal() as db:
        existing = auth_service.get_user_by_name(db, username)
        if existing is not None:
            db.delete(existing)
            db.commit()
        return auth_service.create_user(db, username, password, role)


def _login(client: TestClient, username: str, password: str) -> dict:
    resp = client.post("/api/auth/login", json={"username": username, "password": password})
    assert resp.status_code == 200, resp.text
    return resp.json()


def _auth(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture()
def admin_token(client: TestClient) -> str:
    _make_user("root-admin", auth_service.ROLE_ADMIN, ADMIN_PASS)
    return _login(client, "root-admin", ADMIN_PASS)["token"]


@pytest.fixture()
def user_token(client: TestClient) -> str:
    _make_user("normal-user", auth_service.ROLE_USER, USER_PASS)
    return _login(client, "normal-user", USER_PASS)["token"]


# ---------------------------------------------------------------------- #
# 登录
# ---------------------------------------------------------------------- #
def test_login_returns_token_and_role(client: TestClient) -> None:
    _make_user("alice", auth_service.ROLE_ADMIN, ADMIN_PASS)
    data = _login(client, "alice", ADMIN_PASS)
    assert data["token"]
    assert data["user"]["role"] == "admin"
    assert "password" not in str(data).lower().replace("password_hash", "")

    me = client.get("/api/auth/me", headers=_auth(data["token"])).json()
    assert me["username"] == "alice"


def test_wrong_password_and_unknown_user_are_indistinguishable(client: TestClient) -> None:
    _make_user("bob", auth_service.ROLE_USER, USER_PASS)
    wrong = client.post("/api/auth/login", json={"username": "bob", "password": "totally-wrong"})
    unknown = client.post("/api/auth/login", json={"username": "no-such-user", "password": "whatever-1"})
    assert wrong.status_code == unknown.status_code == 401
    # 文案完全一致：不能据此判断账号是否存在
    assert wrong.json() == unknown.json()


def test_disabled_account_cannot_login(client: TestClient) -> None:
    _make_user("carol", auth_service.ROLE_USER, USER_PASS)
    with SessionLocal() as db:
        user = auth_service.get_user_by_name(db, "carol")
        user.disabled = True
        db.commit()
    resp = client.post("/api/auth/login", json={"username": "carol", "password": USER_PASS})
    assert resp.status_code == 401
    assert resp.json() == {"detail": "用户名或密码错误"}


def test_repeated_failures_are_throttled(client: TestClient) -> None:
    _make_user("dave", auth_service.ROLE_USER, USER_PASS)
    for _ in range(5):
        client.post("/api/auth/login", json={"username": "dave", "password": "wrong-pass"})
    resp = client.post("/api/auth/login", json={"username": "dave", "password": USER_PASS})
    assert resp.status_code == 429
    assert resp.json() == {"detail": "尝试次数过多，请稍后再试"}


# ---------------------------------------------------------------------- #
# 401 / 403
# ---------------------------------------------------------------------- #
ADMIN_ENDPOINTS = [
    ("GET", "/api/admin/users"),
    ("POST", "/api/admin/users"),
    ("PATCH", "/api/admin/users/1"),
    ("DELETE", "/api/admin/users/1"),
    ("GET", "/api/admin/stats"),
]


@pytest.mark.parametrize("method,path", ADMIN_ENDPOINTS)
def test_admin_endpoints_require_token(client: TestClient, method: str, path: str) -> None:
    resp = client.request(method, path, json={} if method in {"POST", "PATCH"} else None)
    assert resp.status_code == 401
    assert resp.headers.get("www-authenticate") == "Bearer"
    assert resp.json() == {"detail": "未登录或登录已过期"}


@pytest.mark.parametrize("method,path", ADMIN_ENDPOINTS)
def test_invalid_token_rejected(client: TestClient, method: str, path: str) -> None:
    resp = client.request(
        method, path, headers=_auth("not-a-real-token"), json={} if method in {"POST", "PATCH"} else None
    )
    assert resp.status_code == 401


@pytest.mark.parametrize("method,path", ADMIN_ENDPOINTS)
def test_normal_user_forbidden_on_admin_endpoints(
    client: TestClient, user_token: str, method: str, path: str
) -> None:
    """普通用户登录成功也只是 403，且响应体只有一句"权限不足"。"""
    resp = client.request(
        method, path, headers=_auth(user_token), json={} if method in {"POST", "PATCH"} else None
    )
    assert resp.status_code == 403
    assert resp.json() == {"detail": "权限不足"}


def test_forbidden_does_not_reveal_whether_resource_exists(client: TestClient, user_token: str) -> None:
    """不存在的 id 与存在的 id 都返回同样的 403，普通用户无法用 404 探测账号。"""
    missing = client.patch("/api/admin/users/999999", json={"role": "admin"}, headers=_auth(user_token))
    existing = client.patch("/api/admin/users/1", json={"role": "admin"}, headers=_auth(user_token))
    assert missing.status_code == existing.status_code == 403
    assert missing.json() == existing.json() == {"detail": "权限不足"}


# ---------------------------------------------------------------------- #
# 管理员可用
# ---------------------------------------------------------------------- #
def test_admin_can_create_and_list_users(client: TestClient, admin_token: str) -> None:
    created = client.post(
        "/api/admin/users",
        json={"username": "stu001", "password": "Stu-2026-pass", "role": "user"},
        headers=_auth(admin_token),
    )
    assert created.status_code == 201, created.text
    assert created.json()["role"] == "user"

    page = client.get("/api/admin/users", headers=_auth(admin_token)).json()
    names = [item["username"] for item in page["items"]]
    assert "stu001" in names
    assert page["total"] >= 1
    # 列表里不能出现密码哈希之类的敏感字段
    assert "password_hash" not in str(page)


def test_new_user_can_login_but_stays_out_of_admin(client: TestClient, admin_token: str) -> None:
    client.post(
        "/api/admin/users",
        json={"username": "stu002", "password": "Stu-2026-pass", "role": "user"},
        headers=_auth(admin_token),
    )
    token = _login(client, "stu002", "Stu-2026-pass")["token"]
    assert client.get("/api/admin/users", headers=_auth(token)).status_code == 403
    # 但普通业务接口可用
    assert client.get("/api/schedules", headers=_auth(token)).status_code == 200


def test_stats_only_for_admin(client: TestClient, admin_token: str, user_token: str) -> None:
    assert client.get("/api/admin/stats", headers=_auth(user_token)).status_code == 403
    data = client.get("/api/admin/stats", headers=_auth(admin_token)).json()
    assert data["admins_total"] >= 1
    assert isinstance(data["schedules_total"], int)


# ---------------------------------------------------------------------- #
# 自我保护
# ---------------------------------------------------------------------- #
def test_admin_cannot_change_own_role_or_disable_self(client: TestClient, admin_token: str) -> None:
    me = client.get("/api/auth/me", headers=_auth(admin_token)).json()
    for payload in ({"role": "user"}, {"disabled": True}):
        resp = client.patch(f"/api/admin/users/{me['id']}", json=payload, headers=_auth(admin_token))
        assert resp.status_code == 409
        assert resp.json() == {"detail": "不能修改自己的角色或禁用自己"}


def test_admin_cannot_delete_self(client: TestClient, admin_token: str) -> None:
    me = client.get("/api/auth/me", headers=_auth(admin_token)).json()
    resp = client.delete(f"/api/admin/users/{me['id']}", headers=_auth(admin_token))
    assert resp.status_code == 409
    assert resp.json() == {"detail": "不能删除自己"}


# ---------------------------------------------------------------------- #
# 令牌生命周期
# ---------------------------------------------------------------------- #
def test_logout_invalidates_token(client: TestClient, user_token: str) -> None:
    assert client.get("/api/auth/me", headers=_auth(user_token)).status_code == 200
    assert client.post("/api/auth/logout", headers=_auth(user_token)).status_code == 204
    assert client.get("/api/auth/me", headers=_auth(user_token)).status_code == 401


def test_expired_token_rejected(client: TestClient, user_token: str) -> None:
    me = client.get("/api/auth/me", headers=_auth(user_token)).json()
    with SessionLocal() as db:
        # 只改当前用户自己的会话，避免误改其他用例遗留的会话
        sessions = db.query(AuthSession).filter(AuthSession.user_id == me["id"]).all()
        assert sessions
        for session in sessions:
            session.expires_at = auth_service.utcnow() - timedelta(seconds=1)
        db.commit()
    assert client.get("/api/auth/me", headers=_auth(user_token)).status_code == 401


def test_password_change_revokes_old_tokens(client: TestClient, admin_token: str, user_token: str) -> None:
    me = client.get("/api/auth/me", headers=_auth(user_token)).json()
    resp = client.patch(
        f"/api/admin/users/{me['id']}", json={"password": "New-2026-pass"}, headers=_auth(admin_token)
    )
    assert resp.status_code == 200
    assert client.get("/api/auth/me", headers=_auth(user_token)).status_code == 401
    # 新密码可登录
    _login(client, me["username"], "New-2026-pass")


def test_weak_password_rejected(client: TestClient, admin_token: str) -> None:
    resp = client.post(
        "/api/admin/users",
        json={"username": "weak001", "password": "12345678", "role": "user"},
        headers=_auth(admin_token),
    )
    assert resp.status_code == 422
    assert "密码" in resp.json()["detail"]


# ---------------------------------------------------------------------- #
# 启动初始化
# ---------------------------------------------------------------------- #
def test_generated_password_always_meets_policy() -> None:
    """随机初始密码必须满足自身策略，否则首次启动就会抛错崩掉。"""
    for _ in range(50):
        password = auth_service.random_password()
        auth_service.check_password_strength(password)  # 不合格会抛 ValueError


def test_bootstrap_admin_creates_usable_admin(client: TestClient) -> None:
    """库里没有任何账号时，启动初始化必须建出一个能登录的管理员。"""
    with SessionLocal() as db:
        db.query(User).delete()
        db.commit()

        auth_service.bootstrap_admin(db)

        admins = db.query(User).filter(User.role == auth_service.ROLE_ADMIN).all()
        assert len(admins) == 1
        assert admins[0].disabled is False
        assert admins[0].password_hash.startswith("pbkdf2_sha256$")
        assert admins[0].owner_key  # 自带数据空间


# ---------------------------------------------------------------------- #
# 数据范围
# ---------------------------------------------------------------------- #
PAYLOAD = {
    "title": "操作系统",
    "type": "course",
    "start_time": "2026-09-07T10:00:00",
    "end_time": "2026-09-07T11:40:00",
}


def test_logged_in_user_scope_ignores_forged_owner_header(client: TestClient, user_token: str) -> None:
    """登录后数据范围由账号决定：改 X-Owner-Key 也看不到别人的数据。"""
    created = client.post("/api/schedules", json=PAYLOAD, headers=_auth(user_token))
    assert created.status_code == 201

    # 伪造一个别人的空间码，仍然只看到自己那一条
    page = client.get(
        "/api/schedules",
        headers={**_auth(user_token), "X-Owner-Key": "someone-else-space"},
    ).json()
    assert page["total"] == 1
    assert page["items"][0]["title"] == "操作系统"

    # 匿名访问那个伪造的空间码 → 0 条（确认伪造无效）
    anon = client.get("/api/schedules", headers={"X-Owner-Key": "someone-else-space"}).json()
    assert anon["total"] == 0


def test_anonymous_space_code_still_works_without_login(client: TestClient) -> None:
    """未开启强制登录时，匿名空间码这条老路径必须继续可用（网页端分享场景）。"""
    headers = {"X-Owner-Key": "anon-demo-space"}
    assert client.post("/api/schedules", json=PAYLOAD, headers=headers).status_code == 201
    assert client.get("/api/schedules", headers=headers).json()["total"] == 1


def test_bad_authorization_header_is_401_not_silent_anonymous(client: TestClient) -> None:
    """带了 Authorization 但格式不对，不能悄悄降级成匿名。"""
    resp = client.get("/api/schedules", headers={"Authorization": "Token abc"})
    assert resp.status_code == 401