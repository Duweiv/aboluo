"""登录相关接口。

    POST /api/auth/login    用户名 + 密码 → 令牌
    POST /api/auth/logout   注销当前令牌
    GET  /api/auth/me       当前身份（用户名、角色）

错误码约定（固定文案，避免信息泄露）：

| 场景 | 码 | 文案 |
| --- | --- | --- |
| 用户名不存在 / 密码错 / 账号被禁用 | 401 | 用户名或密码错误 |
| 短期失败次数超限 | 429 | 尝试次数过多，请稍后再试 |
| 没有令牌 / 令牌无效或过期 | 401 | 未登录或登录已过期 |

"登录成功"只代表拿到令牌，**不代表拥有管理权限**——管理接口另有角色校验。
"""

from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends, Header, HTTPException, status
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import require_user
from ..models import User
from ..services import auth as auth_service

router = APIRouter(prefix="/api/auth", tags=["auth"])


class LoginRequest(BaseModel):
    username: str = Field(..., max_length=64, description="用户名")
    password: str = Field(..., max_length=128, description="密码")


class UserOut(BaseModel):
    """对外暴露的身份信息：不含哈希、不含 owner_key（那是内部数据范围标识）。"""

    id: int
    username: str
    role: str
    disabled: bool
    created_at: datetime | None = None
    last_login_at: datetime | None = None


class LoginOut(BaseModel):
    token: str = Field(..., description="访问令牌，放在 Authorization: Bearer <token> 里")
    token_type: str = "bearer"
    expires_at: datetime
    user: UserOut


def to_user_out(user: User) -> UserOut:
    return UserOut(
        id=user.id,
        username=user.username,
        role=user.role,
        disabled=user.disabled,
        created_at=user.created_at,
        last_login_at=user.last_login_at,
    )


@router.post("/login", response_model=LoginOut, summary="登录并获取令牌")
def login(payload: LoginRequest, db: Session = Depends(get_db)) -> LoginOut:
    try:
        user = auth_service.authenticate(db, payload.username, payload.password)
    except auth_service.LoginLocked as exc:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="尝试次数过多，请稍后再试",
        ) from exc
    except PermissionError as exc:
        # 与"用户不存在""账号禁用"共用一句，防止被用来枚举账号。
        # 这里不能复用 deps.unauthorized()：那句是"未登录或登录已过期"，用来说密码错会误导。
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="用户名或密码错误",
        ) from exc

    token, expires_at = auth_service.issue_token(db, user)
    return LoginOut(token=token, expires_at=expires_at, user=to_user_out(user))


@router.post("/logout", status_code=status.HTTP_204_NO_CONTENT, summary="注销当前令牌")
def logout(
    authorization: str | None = Header(default=None),
    db: Session = Depends(get_db),
    _user: User = Depends(require_user),
) -> None:
    """注销需要有效令牌；注销后该令牌立即失效。"""
    _, _, token = (authorization or "").partition(" ")
    if token.strip():
        auth_service.revoke_token(db, token.strip())


@router.get("/me", response_model=UserOut, summary="查看当前身份")
def me(user: User = Depends(require_user)) -> UserOut:
    return to_user_out(user)