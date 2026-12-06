"""课表导入路由。

    POST /api/timetable/import  把核对过的课表行展开成具体日程并入库

与 /api/extract/timetable 的分工：解析接口只产出"待核对表格"，不写库；
确认无误后由本接口按"周次 × 星期 × 钟点"展开成一次次具体日程。
"""

from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from ..database import get_db
from ..deps import get_owner_key
from ..schemas import (
    SkippedRowOut,
    TimetableImportOut,
    TimetableImportRequest,
)
from ..services.settings_store import get_term_start
from ..services.timetable_import import import_rows

router = APIRouter(prefix="/api/timetable", tags=["timetable"])


@router.post("/import", response_model=TimetableImportOut, summary="课表展开并导入日历")
def import_timetable(
    payload: TimetableImportRequest,
    db: Session = Depends(get_db),
    owner: str = Depends(get_owner_key),
) -> TimetableImportOut:
    """把课表行展开成具体日程。

    展开规则：第 1 周周一 + (周次-1)*7 天 + (星期-1) 天，再叠加开始/结束时刻。
    没有"第 1 周起始日期"就无法展开——直接 400 提示去设置，而不是猜一个开学日。
    """
    term_start = payload.term_start_date or get_term_start(db, owner)
    if term_start is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="尚未设置第 1 周起始日期：无法把周次换算成公历日期，请先到「学期设置」里填写",
        )

    outcome = import_rows(
        db,
        payload.rows,
        term_start,
        type_=payload.type,
        remind_enabled=payload.remind_enabled,
        remind_minutes=payload.remind_minutes,
        source_filename=payload.source_filename,
        owner_key=owner,
    )
    return TimetableImportOut(
        created=outcome.created,
        duplicates=outcome.duplicates,
        occurrences=outcome.occurrences,
        skipped=[SkippedRowOut(title=item.title, reason=item.reason) for item in outcome.skipped],
        term_start_date=term_start,
    )