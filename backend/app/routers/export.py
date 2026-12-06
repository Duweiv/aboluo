"""ICS 导出路由。

    GET /api/schedules/export.ics    （主路径，网页端/App 均使用）
    GET /api/export/ics              （别名，便于第三方对接）

支持按时间范围与类型过滤，方便只导出某一学期 / 某一类日程。
"""

from __future__ import annotations

from datetime import datetime
from urllib.parse import quote

from fastapi import APIRouter, Depends, Query, Response
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import get_owner_key
from ..models import Schedule
from ..schemas import ScheduleType
from ..services.ics import build_calendar_bytes
from ..utils.timeparse import to_local_naive

router = APIRouter(tags=["export"])


def _export(
    db: Session,
    *,
    start: datetime | None,
    end: datetime | None,
    types: list[ScheduleType] | None,
    calendar_name: str,
    owner: str,
) -> Response:
    """查询 → 生成 ICS → 以附件形式返回。"""
    start = to_local_naive(start) if start is not None else None
    end = to_local_naive(end) if end is not None else None
    stmt = select(Schedule).where(Schedule.owner_key == owner)
    if start is not None:
        stmt = stmt.where(Schedule.end_time >= start)
    if end is not None:
        stmt = stmt.where(Schedule.start_time < end)
    if types:
        stmt = stmt.where(Schedule.type.in_([t.value for t in types]))
    schedules = list(db.execute(stmt.order_by(Schedule.start_time.asc())).scalars().all())

    body = build_calendar_bytes(schedules, calendar_name=calendar_name)
    # RFC 5987：中文文件名同时给出 ASCII 回退与 filename*
    ascii_name = "schedules.ics"
    utf8_name = quote(f"{calendar_name}.ics")
    headers = {
        "Content-Disposition": f'attachment; filename="{ascii_name}"; filename*=UTF-8\'\'{utf8_name}',
        "Cache-Control": "no-store",
    }
    return Response(content=body, media_type="text/calendar; charset=utf-8", headers=headers)


@router.get("/api/schedules/export.ics", summary="导出 ICS 日程文件")
def export_ics(
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
    start: datetime | None = Query(None, description="只导出结束时间晚于该时刻的日程"),
    end: datetime | None = Query(None, description="只导出开始时间早于该时刻的日程"),
    types: list[ScheduleType] | None = Query(None, description="按类型过滤，可重复传参"),
    calendar_name: str = Query("我的日程", max_length=50, description="日历名称"),
) -> Response:
    return _export(db, start=start, end=end, types=types, calendar_name=calendar_name, owner=owner)


@router.get("/api/export/ics", summary="导出 ICS（别名路径）")
def export_ics_alias(
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
    start: datetime | None = Query(None),
    end: datetime | None = Query(None),
    types: list[ScheduleType] | None = Query(None),
    calendar_name: str = Query("我的日程", max_length=50),
) -> Response:
    return _export(db, start=start, end=end, types=types, calendar_name=calendar_name, owner=owner)