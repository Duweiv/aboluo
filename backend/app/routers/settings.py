"""应用配置路由。

    GET  /api/settings   读取（第 1 周起始日期等）
    PUT  /api/settings   更新（只改传入的字段）

"第 1 周起始日期"是周次换算公历日期的唯一锚点，未配置时前端应显示
【待确认】而不是自己拍一个日期。
"""

from __future__ import annotations

from datetime import date

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field, field_validator
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import get_owner_key
from ..services.settings_store import (
    get_period_map,
    get_term_start,
    normalize_period_map,
    set_period_map,
    set_term_start,
)

router = APIRouter(prefix="/api/settings", tags=["settings"])


class SettingsOut(BaseModel):
    """对外暴露的配置。``term_start_date`` 为 None 表示尚未配置。"""

    term_start_date: date | None = Field(default=None, description="第 1 周起始日期（周一）")
    term_start_configured: bool = False
    period_map: dict[str, list[str]] = Field(
        default_factory=dict,
        description='节次 → [开始, 结束]，如 {"3-4": ["10:00", "11:40"]}；空表示时间待确认',
    )


class SettingsUpdate(BaseModel):
    """局部更新：不传的字段表示不改，传 null 表示清空。"""

    model_config = {"extra": "forbid"}

    term_start_date: date | None = None
    period_map: dict[str, list[str]] | None = None

    @field_validator("term_start_date", mode="before")
    @classmethod
    def _empty_to_none(cls, value):
        if isinstance(value, str) and not value.strip():
            return None
        return value

    @field_validator("period_map")
    @classmethod
    def _validate_period_map(cls, value):
        if value is None:
            return None
        try:
            return normalize_period_map(value)
        except ValueError as exc:
            raise ValueError(str(exc)) from exc


def _snapshot(db: Session, owner: str) -> SettingsOut:
    term_start = get_term_start(db, owner)
    return SettingsOut(
        term_start_date=term_start,
        term_start_configured=term_start is not None,
        period_map=get_period_map(db, owner),
    )


@router.get("", response_model=SettingsOut, summary="读取应用配置")
def read_settings(db: Session = Depends(get_db), owner: str = Depends(get_owner_key)) -> SettingsOut:
    return _snapshot(db, owner)


@router.put("", response_model=SettingsOut, summary="更新应用配置")
def update_settings(
    payload: SettingsUpdate, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> SettingsOut:
    """只更新请求里出现的字段（``model_fields_set``），避免误清空其它配置。"""
    fields = payload.model_fields_set
    if "term_start_date" in fields:
        set_term_start(db, payload.term_start_date, owner)
    if "period_map" in fields:
        set_period_map(db, payload.period_map, owner)
    return _snapshot(db, owner)