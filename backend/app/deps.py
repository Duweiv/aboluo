"""请求级依赖：空间码（数据归属）与身份/角色校验。

两层身份模型：

1. **账号（可选）**：`Authorization: Bearer <token>`，由 ``/api/auth/login`` 签发。
   登录后数据范围取账号自带的 ``owner_key``，**忽略客户端传来的 X-Owner-Key**，
   防止改个请求头就看到别人的数据。
2. **空间码（匿名）**：`X-Owner-Key`，给"不登录、点开即用"的分享场景兜底。

安全约定：
* 带了令牌但令牌无效/过期 → 401，**不静默降级成匿名**（否则过期后仍能读写，且身份会被混淆）；
* 未登录 → 401；已登录但角色不够 → 403；两种错误文案固定，不透露资源是否存在、需要什么角色；
* 判定只在这里做一次，路由里不要再写 if 判断角色。
"""

from __future__ import annotations

import re
from typing import Annotated

from fastapi import Depends, Header, HTTPException, status
from sqlalchemy.orm import Session

from .config import get_settings
from .database import get_db
from .models import User
from .services import auth as auth_service

# 4-64 位字母/数字/下划线/连字符，够随机也够短，能贴进微信
OWNER_KEY_PATTERN = re.compile(r"^[A-Za-z0-9_-]{4,64}$")

# 未携带空间码时的归属（兼容老版本与单元测试）
DEFAULT_OWNER = "default"

# 统一的错误文案：不含"用户是否存在""哪个角色可以访问""资源是否存在"等线索
_DETAIL_UNAUTHORIZED = "未登录或登录已过期"
_DETAIL_FORBIDDEN = "权限不足"


def unauthorized() -> HTTPException:
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail=_DETAIL_UNAUTHORIZED,
        headers={"WWW-Authenticate": "Bearer"},
    )


def forbidden() -> HTTPException:
    return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=_DETAIL_FORBIDDEN)


def _bearer_token(authorization: str | None) -> str | None:
    if not authorization:
        return None
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token.strip():
        return None
    return token.strip()


def get_optional_user(
    authorization: Annotated[str | None, Header()] = None,
    db: Session = Depends(get_db),
) -> User | None:
    """解析令牌：没有 → None；有但无效 → 401。

    "有但无效"必须报错而不是当匿名处理，否则过期令牌会退化成匿名空间码，
    既掩盖了登录失效，也让用户以为自己还在原来的数据范围里。
    """
    token = _bearer_token(authorization)
    if token is None:
        if authorization:
            # 带了 Authorization 但格式不对，同样按未认证处理
            raise unauthorized()
        return None
    user = auth_service.resolve_token(db, token)
    if user is None:
        raise unauthorized()
    return user


def require_user(user: User | None = Depends(get_optional_user)) -> User:
    """必须登录：否则 401。"""
    if user is None:
        raise unauthorized()
    return user


def require_admin(user: User = Depends(require_user)) -> User:
    """必须是管理员：未登录 401，登录了但角色不是 admin 则 403。

    返回 403 用的是固定文案，不告诉调用方"需要什么角色"，也不回显用户自己的角色。
    """
    if user.role != auth_service.ROLE_ADMIN:
        raise forbidden()
    return user


def get_owner_key(
    x_owner_key: Annotated[str | None, Header(alias="X-Owner-Key")] = None,
    user: User | None = Depends(get_optional_user),
) -> str:
    """数据归属：登录用户取账号自有空间码，匿名则取请求头里的空间码。"""
    if user is not None:
        # 登录后一律以账号为准：伪造 X-Owner-Key 无效
        return user.owner_key

    settings = get_settings()
    if settings.require_auth:
        # 运维开启"强制登录"后，匿名访问数据接口一律 401
        raise unauthorized()

    if x_owner_key is None:
        return DEFAULT_OWNER
    key = x_owner_key.strip()
    if not key:
        return DEFAULT_OWNER
    if not OWNER_KEY_PATTERN.match(key):
        raise HTTPException(
            status_code=400,
            detail="空间码格式不正确：只允许 4-64 位字母、数字、下划线或连字符",
        )
    return key