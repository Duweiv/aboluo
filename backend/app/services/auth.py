"""账号、会话与角色相关的服务函数。

安全约定（改代码前先读）：

* **密码**用 PBKDF2-HMAC-SHA256 + 每用户随机盐，迭代 24 万次，只存哈希；
* **令牌**只在创建时返回一次，库里只存 SHA-256 摘要；
* 登录失败一律回同一句"用户名或密码错误"，不区分"用户不存在 / 密码错 / 账号被禁用"，
  避免被用来枚举账号；
* 角色只有 ``admin`` / ``user`` 两种，判定集中在 ``deps.require_admin`` 一处。
"""

from __future__ import annotations

import base64
import hashlib
import logging
import secrets
import string
from datetime import datetime, timedelta, timezone

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..config import get_settings
from ..models import AuthSession, User

logger = logging.getLogger("schedule-extract")

ROLE_ADMIN = "admin"
ROLE_USER = "user"
VALID_ROLES = (ROLE_ADMIN, ROLE_USER)

_PBKDF2_ITERATIONS = 240_000
_PASSWORD_MIN_LENGTH = 8


def utcnow() -> datetime:
    """与模型一致的朴素 UTC 时间。"""
    return datetime.now(timezone.utc).replace(tzinfo=None)


# ---------------------------------------------------------------------- #
# 密码
# ---------------------------------------------------------------------- #
def hash_password(password: str) -> str:
    """生成 ``pbkdf2_sha256$迭代次数$盐$哈希`` 形式的字符串。"""
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, _PBKDF2_ITERATIONS)
    return "pbkdf2_sha256${}${}${}".format(
        _PBKDF2_ITERATIONS,
        base64.b64encode(salt).decode(),
        base64.b64encode(digest).decode(),
    )


def verify_password(password: str, stored: str) -> bool:
    """校验密码；格式损坏时返回 False（不抛异常，避免把内部结构暴露给调用方）。"""
    try:
        algorithm, iterations, salt_b64, digest_b64 = stored.split("$")
        if algorithm != "pbkdf2_sha256":
            return False
        salt = base64.b64decode(salt_b64)
        expected = base64.b64decode(digest_b64)
        actual = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, int(iterations))
    except (ValueError, TypeError):
        return False
    return secrets.compare_digest(actual, expected)


def random_password(length: int = 16) -> str:
    """生成一个**必定**满足密码策略的随机密码。

    不能直接  secrets.token_urlsafe()：它有约 4% 的概率生成"纯字母"密码，
    而纯字母会被 check_password_strength 拒绝——首次启动就会因此崩掉。
    """
    letters = string.ascii_letters
    digits = string.digits
    while True:
        candidate = "".join(secrets.choice(letters + digits) for _ in range(length))
        try:
            check_password_strength(candidate)
            return candidate
        except ValueError:  # 纯字母/纯数字，重新生成
            continue


def check_password_strength(password: str) -> None:
    """弱密码直接拒绝；由路由层转成 422 并给出具体原因（此处不涉及敏感信息）。"""
    if len(password) < _PASSWORD_MIN_LENGTH:
        raise ValueError(f"密码至少 {_PASSWORD_MIN_LENGTH} 位")
    if password.isdigit() or password.isalpha():
        raise ValueError("密码不能是纯数字或纯字母")


# ---------------------------------------------------------------------- #
# 账号
# ---------------------------------------------------------------------- #
def new_owner_key() -> str:
    """账号专属空间码：``u-`` + 随机串，与匿名空间码同一命名空间但不冲突。"""
    alphabet = "abcdefghijkmnpqrstuvwxyz23456789"
    return "u-" + "".join(secrets.choice(alphabet) for _ in range(16))


def get_user(db: Session, user_id: int) -> User | None:
    return db.get(User, user_id)


def get_user_by_name(db: Session, username: str) -> User | None:
    return db.scalar(select(User).where(User.username == username))


def count_admins(db: Session, *, exclude_id: int | None = None) -> int:
    """统计可用管理员数量；用于"不能把最后一个管理员降级/删除"的保护。"""
    stmt = select(func.count()).select_from(User).where(User.role == ROLE_ADMIN, User.disabled.is_(False))
    if exclude_id is not None:
        stmt = stmt.where(User.id != exclude_id)
    return int(db.scalar(stmt) or 0)


def create_user(db: Session, username: str, password: str, role: str = ROLE_USER) -> User:
    """创建账号。用户名重复/角色非法/弱密码都抛 ValueError，由调用方转 4xx。"""
    name = (username or "").strip()
    if not (3 <= len(name) <= 32):
        raise ValueError("用户名长度需为 3-32 位")
    if not name.replace("_", "").replace(".", "").replace("-", "").isalnum():
        raise ValueError("用户名只能包含字母、数字、下划线、点或连字符")
    if role not in VALID_ROLES:
        raise ValueError("角色只能是 admin 或 user")
    check_password_strength(password)
    if get_user_by_name(db, name) is not None:
        # 对管理员来说这是必要提示；该接口本身已要求管理员身份，不构成对外泄露
        raise ValueError("用户名已存在")

    user = User(username=name, password_hash=hash_password(password), role=role, owner_key=new_owner_key())
    db.add(user)
    db.commit()
    db.refresh(user)
    return user


# ---------------------------------------------------------------------- #
# 会话令牌
# ---------------------------------------------------------------------- #
def _digest(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def issue_token(db: Session, user: User) -> tuple[str, datetime]:
    """签发令牌；返回 (明文令牌, 过期时间)。明文只在这一次返回。"""
    settings = get_settings()
    token = secrets.token_urlsafe(32)
    expires_at = utcnow() + timedelta(hours=settings.auth_token_ttl_hours)
    db.add(AuthSession(user_id=user.id, token_hash=_digest(token), expires_at=expires_at))
    user.last_login_at = utcnow()
    db.commit()
    return token, expires_at


def resolve_token(db: Session, token: str) -> User | None:
    """令牌 → 用户；过期/被禁用/不存在都返回 None（调用方统一回 401，不区分原因）。"""
    session = db.scalar(select(AuthSession).where(AuthSession.token_hash == _digest(token)))
    if session is None:
        return None
    if session.expires_at <= utcnow():
        db.delete(session)
        db.commit()
        return None
    user = db.get(User, session.user_id)
    if user is None or user.disabled:
        return None
    return user


def revoke_token(db: Session, token: str) -> None:
    session = db.scalar(select(AuthSession).where(AuthSession.token_hash == _digest(token)))
    if session is not None:
        db.delete(session)
        db.commit()


def revoke_user_sessions(db: Session, user_id: int) -> None:
    """改密码 / 禁用 / 改角色后调用，强制旧令牌失效。"""
    for session in db.scalars(select(AuthSession).where(AuthSession.user_id == user_id)).all():
        db.delete(session)
    db.commit()


# ---------------------------------------------------------------------- #
# 登录（带失败计数）
# ---------------------------------------------------------------------- #
class LoginLocked(Exception):
    """短时间内失败次数过多。"""


def authenticate(db: Session, username: str, password: str) -> User:
    """校验用户名密码。

    * 账号不存在、密码错误、账号禁用 → 统一抛 ``PermissionError``（路由层回同一句话）；
    * 失败次数超限 → ``LoginLocked``（路由层回 429）。
    """
    settings = get_settings()
    user = get_user_by_name(db, (username or "").strip())

    # 账号不存在时也要走一遍哈希，避免用响应时间差判断账号是否存在
    if user is None:
        hash_password(password)
        raise PermissionError("用户名或密码错误")

    if user.locked_until is not None and user.locked_until > utcnow():
        raise LoginLocked("尝试次数过多，请稍后再试")

    if not verify_password(password, user.password_hash):
        user.failed_attempts += 1
        if user.failed_attempts >= settings.auth_max_failures:
            user.locked_until = utcnow() + timedelta(seconds=settings.auth_lock_seconds)
            user.failed_attempts = 0
            logger.warning("账号 %s 连续登录失败，已临时锁定", user.username)
        db.commit()
        raise PermissionError("用户名或密码错误")

    if user.disabled:
        raise PermissionError("用户名或密码错误")

    user.failed_attempts = 0
    user.locked_until = None
    db.commit()
    return user


# ---------------------------------------------------------------------- #
# 初始化
# ---------------------------------------------------------------------- #
def bootstrap_admin(db: Session) -> None:
    """启动时保证至少有一个管理员。

    * 已有管理员 → 什么都不做；
    * 没有 → 用 ``ADMIN_USERNAME`` / ``ADMIN_PASSWORD`` 创建；
    * 密码留空则随机生成并打印一次（宁可让运维去日志里找，也不留默认弱口令）。
    """
    settings = get_settings()
    if count_admins(db) > 0:
        return

    username = settings.admin_username.strip() or "admin"
    password = settings.admin_password.strip()
    generated = not password
    if generated:
        password = random_password()

    existing = get_user_by_name(db, username)
    if existing is not None:
        existing.role = ROLE_ADMIN
        existing.disabled = False
        if generated:
            existing.password_hash = hash_password(password)
            revoke_user_sessions(db, existing.id)
        db.commit()
        logger.warning("已将已存在的账号 %s 提升为管理员", username)
    else:
        create_user(db, username, password, ROLE_ADMIN)

    if generated:
        # 只打印一次：首次启动的临时口令，登录后请立刻修改
        logger.warning(
            "首次启动：已创建管理员 %s，临时密码 %s（仅本次打印，请登录后立即修改）", username, password
        )
    else:
        logger.info("已按环境变量创建管理员账号 %s", username)