"""元信息 / 健康检查 / JSON Schema 路由。"""

from __future__ import annotations

from typing import Any

from fastapi import APIRouter, Depends
from sqlalchemy import text
from sqlalchemy.orm import Session

from ..config import get_settings
from ..database import get_db
from ..deps import get_owner_key
from ..schemas import TYPE_LABELS, HealthOut, MetaOut, ScheduleCreate, TypeOption
from ..services.settings_store import get_term_start

router = APIRouter(prefix="/api", tags=["meta"])


@router.get("/health", response_model=HealthOut, summary="健康检查")
def health(db: Session = Depends(get_db)) -> HealthOut:
    """返回服务状态；数据库不可用时返回 500（由 SQLAlchemy 异常触发）。"""
    settings = get_settings()
    db.execute(text("SELECT 1"))
    return HealthOut(
        version=settings.app_version,
        llm_enabled=settings.llm_enabled,
        database="sqlite" if settings.database_url.startswith("sqlite") else "external",
    )


@router.get("/meta", response_model=MetaOut, summary="系统元信息")
def meta(db: Session = Depends(get_db), owner: str = Depends(get_owner_key)) -> MetaOut:
    """前端启动时拉取：类型下拉、上传限制、是否启用大模型、第 1 周起始日期。"""
    settings = get_settings()
    return MetaOut(
        app_name=settings.app_name,
        version=settings.app_version,
        tz_name=settings.tz_name,
        llm_enabled=settings.llm_enabled,
        llm_model=settings.llm_model,
        types=[TypeOption(value=key, label=label) for key, label in TYPE_LABELS.items()],
        max_upload_bytes=settings.max_upload_bytes,
        term_start_date=get_term_start(db, owner),
    )


@router.get("/schema/schedule", summary="获取日程 JSON Schema")
def schedule_json_schema() -> dict[str, Any]:
    """输出 ScheduleCreate 的 JSON Schema。

    第三方或 App 端可据此生成表单校验，保证与后端规则一致（同一份模型定义）。
    """
    return ScheduleCreate.model_json_schema()