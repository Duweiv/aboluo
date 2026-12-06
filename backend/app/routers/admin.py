"""管理接口（``/api/admin/*``）。

**整组路由都要求管理员身份**：路由级依赖 ``dependencies=[Depends(require_admin)]`` 先于
任何业务逻辑执行，所以普通用户即使登录成功也会在进入函数前被 403 拦掉，
不会执行查询、也不会因为"资源不存在"而泄露任何多余信息。

    GET    /api/admin/users            账号列表
    POST   /api/admin/users            新建账号
    PATCH  /api/admin/users/{id}       改角色 / 禁用 / 重置密码
    DELETE /api/admin/users/{id}       删除账号（可选清理其数据）
    GET    /api/admin/stats            概览

安全约束：
* 不能删除或降级**最后一个**可用管理员（避免把自己锁在门外）；
* 不能删除自己、不能取消自己的管理员身份；
* 改密码 / 禁用 / 改角色后，该账号的旧令牌立即失效；
* 删除账号默认**不删数据**，需显式 ``?purge=true``。
"""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field
from sqlalchemy import delete, func, select
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import require_admin
from ..models import AppSetting, AuthSession, Schedule, User
from ..services import auth as auth_service
from .auth import UserOut, to_user_out

# 路由级依赖：进入任何函数之前先做管理员校验（401 / 403 在这里就返回）
router = APIRouter(
    prefix="/api/admin",
    tags=["admin"],
    dependencies=[Depends(require_admin)],
)


class UserCreate(BaseModel):
    username: str = Field(..., max_length=32)
    password: str = Field(..., max_length=128)
    role: str = Field(default=auth_service.ROLE_USER, pattern="^(admin|user)$")


class UserUpdate(BaseModel):
    role: str | None = Field(default=None, pattern="^(admin|user)$")
    disabled: bool | None = None
    password: str | None = Field(default=None, max_length=128)


class UserPage(BaseModel):
    total: int
    items: list[UserOut]


class StatsOut(BaseModel):
    users_total: int
    admins_total: int
    disabled_total: int
    schedules_total: int
    active_sessions: int


def _get_user_or_404(db: Session, user_id: int) -> User:
    """只有已通过管理员校验的调用才会走到这里，因此 404 不构成信息泄露。"""
    user = db.get(User, user_id)
    if user is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="账号不存在")
    return user


@router.get("/users", response_model=UserPage, summary="账号列表")
def list_users(
    db: Session = Depends(get_db),
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
) -> UserPage:
    total = int(db.scalar(select(func.count()).select_from(User)) or 0)
    users = list(
        db.scalars(select(User).order_by(User.id.asc()).limit(limit).offset(offset)).all()
    )
    return UserPage(total=total, items=[to_user_out(u) for u in users])


@router.post(
    "/users",
    response_model=UserOut,
    status_code=status.HTTP_201_CREATED,
    summary="新建账号",
)
def create_user(payload: UserCreate, db: Session = Depends(get_db)) -> UserOut:
    try:
        user = auth_service.create_user(db, payload.username, payload.password, payload.role)
    except ValueError as exc:
        # 弱密码、重名等属于"可安全告知"的输入错误
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
    return to_user_out(user)


@router.patch("/users/{user_id}", response_model=UserOut, summary="改角色 / 禁用 / 重置密码")
def update_user(
    user_id: int,
    payload: UserUpdate,
    db: Session = Depends(get_db),
    admin: User = Depends(require_admin),
) -> UserOut:
    user = _get_user_or_404(db, user_id)
    fields = payload.model_fields_set

    if user.id == admin.id:
        if fields & {"disabled", "role"}:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="不能修改自己的角色或禁用自己",
            )

    if "role" in fields and payload.role is not None and payload.role != user.role:
        if user.role == auth_service.ROLE_ADMIN and auth_service.count_admins(db, exclude_id=user.id) == 0:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="系统至少需要保留一个可用管理员",
            )
        user.role = payload.role
        auth_service.revoke_user_sessions(db, user.id)

    if "disabled" in fields and payload.disabled is not None and payload.disabled != user.disabled:
        if payload.disabled and user.role == auth_service.ROLE_ADMIN:
            if auth_service.count_admins(db, exclude_id=user.id) == 0:
                raise HTTPException(
                    status_code=status.HTTP_409_CONFLICT,
                    detail="系统至少需要保留一个可用管理员",
                )
        user.disabled = payload.disabled
        if payload.disabled:
            auth_service.revoke_user_sessions(db, user.id)

    if "password" in fields and payload.password is not None:
        try:
            auth_service.check_password_strength(payload.password)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_CONTENT, detail=str(exc)) from exc
        user.password_hash = auth_service.hash_password(payload.password)
        user.failed_attempts = 0
        user.locked_until = None
        auth_service.revoke_user_sessions(db, user.id)

    db.commit()
    db.refresh(user)
    return to_user_out(user)


@router.delete(
    "/users/{user_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    summary="删除账号",
)
def delete_user(
    user_id: int,
    purge: bool = Query(False, description="true 时连带删除该账号的日程与设置"),
    db: Session = Depends(get_db),
    admin: User = Depends(require_admin),
) -> None:
    user = _get_user_or_404(db, user_id)
    if user.id == admin.id:
        raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail="不能删除自己")
    if user.role == auth_service.ROLE_ADMIN and auth_service.count_admins(db, exclude_id=user.id) == 0:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="系统至少需要保留一个可用管理员",
        )

    if purge:
        db.execute(delete(Schedule).where(Schedule.owner_key == user.owner_key))
        db.execute(delete(AppSetting).where(AppSetting.owner_key == user.owner_key))

    db.execute(delete(AuthSession).where(AuthSession.user_id == user.id))
    db.delete(user)
    db.commit()


@router.get("/stats", response_model=StatsOut, summary="概览统计")
def stats(db: Session = Depends(get_db)) -> StatsOut:
    def _count(stmt) -> int:
        return int(db.scalar(stmt) or 0)

    return StatsOut(
        users_total=_count(select(func.count()).select_from(User)),
        admins_total=_count(
            select(func.count()).select_from(User).where(
                User.role == auth_service.ROLE_ADMIN, User.disabled.is_(False)
            )
        ),
        disabled_total=_count(select(func.count()).select_from(User).where(User.disabled.is_(True))),
        schedules_total=_count(select(func.count()).select_from(Schedule)),
        active_sessions=_count(
            select(func.count()).select_from(AuthSession).where(AuthSession.expires_at > auth_service.utcnow())
        ),
    )