"""文本 / 文件提取路由。

    POST /api/extract/text       粘贴文本提取
    POST /api/extract/file       上传 .txt/.docx/.pdf 提取
    POST /api/extract/timetable  解析教务系统课表 PDF（按坐标还原星期列与节次）

前两个接口共享同一条处理管线（services/extractor.py），并可选 save=true 直接入库；
课表接口只做"解析 + 待确认标注"，核对通过后再走 /api/schedules/bulk 入库。
"""

from __future__ import annotations

import json
import logging
import re
from datetime import date
from typing import Sequence

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile, status
from sqlalchemy.orm import Session

from ..config import get_settings
from ..database import get_db
from ..deps import get_owner_key
from ..schemas import (
    ExtractionResult,
    ExtractTextRequest,
    ScheduleCreate,
    ScheduleRead,
    TimetableParseOut,
    TimetableRowOut,
)
from ..services.documents import DocumentError, extract_text_from_bytes
from ..services.extractor import extract_from_text
from ..services.ics import build_calendar  # noqa: F401  (保持模块导入顺序稳定)
from ..services.settings_store import get_period_map, normalize_period_map
from ..services.timetable import parse_timetable_pdf
from .schedules import _persist

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/extract", tags=["extract"])

# 节次时间对照里允许的时钟格式
_CLOCK_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")


def _parse_default_date(raw: str | None) -> date | None:
    """解析前端传入的基准日期（"YYYY-MM-DD"），非法值给出 400 而不是静默忽略。"""
    if not raw:
        return None
    try:
        return date.fromisoformat(raw.strip())
    except ValueError as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"default_date 格式应为 YYYY-MM-DD，收到：{raw}",
        ) from exc


def _save_items(
    db: Session, items: Sequence[ScheduleCreate], filename: str | None = None, owner: str = "default"
) -> list[ScheduleRead]:
    """把提取结果批量落库；任一条失败抛异常由 FastAPI 转 500。"""
    saved: list[ScheduleRead] = []
    for item in items:
        payload = item.model_copy(update={"source_filename": filename} if filename else {})
        schedule = _persist(db, payload, owner)
        saved.append(ScheduleRead.model_validate(schedule))
    return saved


@router.post("/text", response_model=ExtractionResult, summary="从粘贴文本中提取日程")
async def extract_from_pasted_text(
    payload: ExtractTextRequest, db: Session = Depends(get_db), owner: str = Depends(get_owner_key)
) -> ExtractionResult:
    """粘贴文本 → 大模型（或规则）提取 → 可选入库。"""
    base_date = _parse_default_date(payload.default_date)
    result = await extract_from_text(payload.text, base_date=base_date)
    if payload.save and result.items:
        result.saved = _save_items(db, result.items, owner=owner)
    return result


@router.post("/file", response_model=ExtractionResult, summary="从 txt/docx/pdf 文件中提取日程")
async def extract_from_file(
    file: UploadFile = File(..., description="txt / docx / 文本型 pdf"),
    save: bool = Form(False, description="是否提取后直接入库"),
    default_date: str | None = Form(None, description="基准日期 YYYY-MM-DD"),
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> ExtractionResult:
    """上传文件 → 解析文本 → 提取 → 可选入库。"""
    base_date = _parse_default_date(default_date)
    raw = await file.read()  # 已在 documents 中做过大小校验
    try:
        text = extract_text_from_bytes(file.filename or "upload.txt", raw)
    except DocumentError as exc:
        # 文档类错误是可预期的，转成 4xx 并带上机器可读的 code
        raise HTTPException(
            status_code=exc.status_code,
            detail={"code": exc.code, "message": exc.message},
        ) from exc

    try:
        result = await extract_from_text(text, base_date=base_date, filename=file.filename)
    finally:
        await file.close()

    if save and result.items:
        result.saved = _save_items(db, result.items, filename=file.filename, owner=owner)
    return result


def _parse_period_map(raw: str | None) -> dict[str, list[str]] | None:
    """解析"节次 → 起止时间"对照表。

    期望形如 ``{"3-4": ["10:00","11:40"]}``，键也可以是单个节次 ``"3"``。
    没有提供就返回 None，交给调用方回退到"设置里保存的对照表"。
    """
    if not raw or not raw.strip():
        return None
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"period_map 不是合法 JSON：{exc.msg}",
        ) from exc
    try:
        return normalize_period_map(data) or None
    except ValueError as exc:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc


@router.post("/timetable", response_model=TimetableParseOut, summary="解析教务系统课表 PDF")
async def parse_timetable_file(
    file: UploadFile = File(..., description="教务系统导出的课表 PDF"),
    period_map: str | None = Form(None, description='节次时间对照 JSON，如 {"3-4":["10:00","11:40"]}'),
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> TimetableParseOut:
    """按坐标还原"星期列 + 节次"，输出标准课程表格供人工核对。

    为什么单独一个接口：课表 PDF 的星期信息只存在于坐标里，通用的
    "提取文本 → 抽取日程" 管线拿不到列信息，硬塞进去只会产出错数据。

    时间补齐顺序：请求里的 ``period_map`` → 设置里保存的对照表 → 都没有就标待确认。
    """
    settings = get_settings()
    raw = await file.read()
    if len(raw) > settings.max_upload_bytes:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail=f"文件超过上限 {settings.max_upload_bytes // 1024 // 1024} MB",
        )
    if not (file.filename or "").lower().endswith(".pdf"):
        raise HTTPException(status_code=415, detail="课表解析目前只支持 PDF")
    await file.close()

    mapping = _parse_period_map(period_map) or get_period_map(db, owner)
    try:
        parse = parse_timetable_pdf(raw, period_map=mapping)
    except Exception as exc:  # noqa: BLE001 - 损坏的 PDF 统一转 422
        logger.warning("课表解析失败：%s", exc)
        raise HTTPException(status_code=422, detail=f"PDF 解析失败：{exc}") from exc

    rows = [
        TimetableRowOut(
            title=row.title,
            weekday=row.weekday,
            weekday_label=row.weekday_label,
            period_start=row.period_start,
            period_end=row.period_end,
            period_label=row.period_label,
            weeks_text=row.weeks_text,
            week_start=row.week_start,
            week_end=row.week_end,
            week_parity=row.week_parity,
            location=row.location,
            campus=row.campus,
            teacher=row.teacher,
            teaching_class=row.teaching_class,
            start_time=row.start_time,
            end_time=row.end_time,
            pending=list(dict.fromkeys(row.pending)),
        )
        for row in parse.rows
    ]
    return TimetableParseOut(
        rows=rows,
        warnings=parse.warnings,
        notes=parse.notes,
        page_count=parse.page_count,
        fragment_count=parse.fragment_count,
    )