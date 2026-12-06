"""日程 CRUD 路由。

接口一览（详见 /docs）：
    GET    /api/schedules              列表（按时间范围/类型/关键词过滤）
    POST   /api/schedules              新建
    GET    /api/schedules/{id}         详情
    PATCH  /api/schedules/{id}         局部更新
    PUT    /api/schedules/{id}         整体更新
    DELETE /api/schedules/{id}         删除
    POST   /api/schedules/bulk         批量新建
    POST   /api/schedules/bulk-delete  批量删除
    POST   /api/schedules/validate     JSON 校验（不落库）
"""

from __future__ import annotations

from datetime import datetime
from typing import Any

from fastapi import APIRouter, Body, Depends, HTTPException, Query, Response, status
from fastapi.exceptions import RequestValidationError
from pydantic import ValidationError
from sqlalchemy import func, or_, select
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import get_owner_key
from ..models import Schedule
from ..schemas import (
    MAX_REMIND_MINUTES,
    BulkCreateRequest,
    FieldError,
    ScheduleCreate,
    ScheduleRead,
    ScheduleType,
    ScheduleUpdate,
    SchedulesPage,
    ValidationReport,
)
from ..utils.timeparse import to_local_naive

router = APIRouter(prefix="/api/schedules", tags=["schedules"])

# ORM 与 Pydantic 之间需要同步的列（不含 id / 时间戳 / 计算字段）
COLUMN_FIELDS = (
    "title",
    "type",
    "start_time",
    "end_time",
    "location",
    "notes",
    "remind_enabled",
    "remind_minutes",
    "extracted_by",
    "source_snippet",
    "source_filename",
)


# ---------------------------------------------------------------------- #
# 内部工具
# ---------------------------------------------------------------------- #
def _columns_from_payload(payload: ScheduleCreate) -> dict[str, Any]:
    """把校验过的请求体转换成可直接赋值给 ORM 的字典。"""
    data = payload.model_dump(include=set(COLUMN_FIELDS))
    data["type"] = payload.type.value if isinstance(payload.type, ScheduleType) else str(payload.type)
    return data


def _persist(db: Session, payload: ScheduleCreate, owner: str) -> Schedule:
    """新增一条日程并提交（写入指定的空间码）。"""
    schedule = Schedule(**_columns_from_payload(payload), owner_key=owner)
    db.add(schedule)
    db.commit()
    db.refresh(schedule)
    return schedule


def _get_or_404(db: Session, schedule_id: int, owner: str) -> Schedule:
    """取一条属于当前空间的日程；别人的 id 一律当不存在，避免越权与信息泄露。"""
    schedule = db.get(Schedule, schedule_id)
    if schedule is None or schedule.owner_key != owner:
        raise HTTPException(status_code=404, detail=f"日程 {schedule_id} 不存在")
    return schedule


def _merge_update(schedule: Schedule, payload: ScheduleUpdate) -> ScheduleCreate:
    """把"局部更新"合并到现有记录上，再用 ScheduleCreate 做一次完整校验。

    这样"只改开始时间导致结束早于开始"之类的错误会被拦截，而不是写进数据库。
    """
    merged: dict[str, Any] = {
        "title": schedule.title,
        "type": schedule.type,
        "start_time": schedule.start_time,
        "end_time": schedule.end_time,
        "location": schedule.location,
        "notes": schedule.notes,
        "remind_enabled": schedule.remind_enabled,
        "remind_minutes": schedule.remind_minutes,
        "extracted_by": schedule.extracted_by,
        "source_snippet": schedule.source_snippet,
        "source_filename": schedule.source_filename,
    }
    merged.update(payload.model_dump(exclude_unset=True))
    # 类型可能被传成枚举/字符串，统一交给模型校验
    return ScheduleCreate(**merged)


# ---------------------------------------------------------------------- #
# 列表 / 详情
# ---------------------------------------------------------------------- #
@router.get("", response_model=SchedulesPage, summary="按条件查询日程")
def list_schedules(
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
    start: datetime | None = Query(None, description="开始时间下限（含），ISO8601"),
    end: datetime | None = Query(None, description="结束时间上限（不含），ISO8601"),
    type: ScheduleType | None = Query(None, description="按类型过滤"),
    keyword: str | None = Query(None, max_length=100, description="标题/备注/地点关键词"),
    limit: int = Query(500, ge=1, le=2000, description="返回条数上限"),
    offset: int = Query(0, ge=0, description="偏移量"),
) -> SchedulesPage:
    """按时间窗过滤：只要日程与 [start, end) 有交集就返回（便于日历取月视图数据）。

    前端（FullCalendar）传来的是带时区的 ISO 串，而库里存的是本地朴素时间，
    因此必须先把入参归一化成"本地朴素时间"，否则 SQLite 会按字符串比较，
    出现"日期范围内明明有日程却查不到"的问题。
    """
    start = to_local_naive(start) if start is not None else None
    end = to_local_naive(end) if end is not None else None

    stmt = select(Schedule).where(Schedule.owner_key == owner)
    if start is not None:
        stmt = stmt.where(Schedule.end_time >= start)
    if end is not None:
        stmt = stmt.where(Schedule.start_time < end)
    if type is not None:
        stmt = stmt.where(Schedule.type == type.value)
    if keyword:
        like = f"%{keyword.strip()}%"
        stmt = stmt.where(
            or_(Schedule.title.like(like), Schedule.notes.like(like), Schedule.location.like(like))
        )

    # 用 COUNT 子查询统计总数，避免把整表读进内存
    total = db.execute(select(func.count()).select_from(stmt.subquery())).scalar_one()
    stmt = stmt.order_by(Schedule.start_time.asc()).offset(offset).limit(limit)
    items = list(db.execute(stmt).scalars().all())
    return SchedulesPage(total=total, items=[ScheduleRead.model_validate(item) for item in items])


@router.get("/{schedule_id}", response_model=ScheduleRead, summary="获取单条日程")
def get_schedule(
    schedule_id: int, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> ScheduleRead:
    return ScheduleRead.model_validate(_get_or_404(db, schedule_id, owner))


# ---------------------------------------------------------------------- #
# 创建
# ---------------------------------------------------------------------- #
@router.post("", response_model=ScheduleRead, status_code=status.HTTP_201_CREATED, summary="新建日程")
def create_schedule(
    payload: ScheduleCreate, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> ScheduleRead:
    schedule = _persist(db, payload, owner)
    return ScheduleRead.model_validate(schedule)


@router.post("/bulk", response_model=list[ScheduleRead], status_code=status.HTTP_201_CREATED, summary="批量新建日程")
def bulk_create(
    payload: BulkCreateRequest, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> list[ScheduleRead]:
    """提取结果"一键保存"走这里：任意一条失败会导致整批回滚，保证一致性。"""
    schedules = [Schedule(**_columns_from_payload(item), owner_key=owner) for item in payload.items]
    db.add_all(schedules)
    db.commit()
    for schedule in schedules:
        db.refresh(schedule)
    return [ScheduleRead.model_validate(schedule) for schedule in schedules]


# ---------------------------------------------------------------------- #
# 更新
# ---------------------------------------------------------------------- #
@router.patch("/{schedule_id}", response_model=ScheduleRead, summary="局部更新日程")
def update_schedule(
    schedule_id: int,
    payload: ScheduleUpdate,
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> ScheduleRead:
    schedule = _get_or_404(db, schedule_id, owner)
    try:
        merged = _merge_update(schedule, payload)
    except ValidationError as exc:
        # 合并后整体不合法（例如只改开始时间导致区间倒置）→ 按字段校验错误返回 422
        raise RequestValidationError(exc.errors()) from exc
    data = _columns_from_payload(merged)
    # 只写回实际提交的字段（其余保持原值，避免合并时覆盖未提交字段）
    touched = payload.model_fields_set
    for field, value in data.items():
        if field in touched or field in ("title", "start_time", "end_time", "type"):
            setattr(schedule, field, value)
    db.commit()
    db.refresh(schedule)
    return ScheduleRead.model_validate(schedule)


@router.put("/{schedule_id}", response_model=ScheduleRead, summary="整体更新日程")
def replace_schedule(
    schedule_id: int,
    payload: ScheduleCreate,
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> ScheduleRead:
    schedule = _get_or_404(db, schedule_id, owner)
    for field, value in _columns_from_payload(payload).items():
        setattr(schedule, field, value)
    db.commit()
    db.refresh(schedule)
    return ScheduleRead.model_validate(schedule)


# ---------------------------------------------------------------------- #
# 删除
# ---------------------------------------------------------------------- #
@router.delete("/{schedule_id}", status_code=status.HTTP_204_NO_CONTENT, summary="删除日程")
def delete_schedule(
    schedule_id: int, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> Response:
    schedule = _get_or_404(db, schedule_id, owner)
    db.delete(schedule)
    db.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/bulk-delete", summary="批量删除日程")
def bulk_delete(
    ids: list[int] = Body(..., embed=True, description="要删除的日程 ID 列表"),
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> dict[str, int]:
    if not ids:
        return {"deleted": 0}
    # 只删当前空间的记录：传别人的 id 会被过滤掉
    schedules = list(
        db.execute(select(Schedule).where(Schedule.id.in_(ids), Schedule.owner_key == owner)).scalars().all()
    )
    for schedule in schedules:
        db.delete(schedule)
    db.commit()
    return {"deleted": len(schedules)}


# ---------------------------------------------------------------------- #
# JSON 校验
# ---------------------------------------------------------------------- #
def _error_items(exc: ValidationError) -> list[FieldError]:
    """把 Pydantic 的 ValidationError 拍平成前端友好的结构。"""
    items: list[FieldError] = []
    for error in exc.errors():
        loc: list[str | int] = []
        for part in error.get("loc", ()):  # 保持层级，前端可定位到具体字段
            loc.append(part if isinstance(part, int) else str(part))
        items.append(FieldError(loc=loc, msg=str(error.get("msg", "校验失败")), type=str(error.get("type", "value_error"))))
    return items


@router.post("/validate", response_model=ValidationReport, summary="校验日程 JSON（不落库）")
def validate_schedule(
    payload: dict[str, Any] = Body(..., description="待校验的日程 JSON"),
) -> ValidationReport:
    """前端保存前预校验；也方便第三方对接时排查字段问题。

    校验规则与真正入库完全一致（同一个 Pydantic 模型），因此 validate 通过后再提交不会 422。
    """
    try:
        validated = ScheduleCreate(**payload)
    except ValidationError as exc:
        return ValidationReport(ok=False, errors=_error_items(exc))
    return ValidationReport(ok=True, normalized=validated.model_dump(mode="json"))