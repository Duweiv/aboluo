"""把核对通过的课表行展开成具体日程。

一条课表信息（周三 第 3-4 节 1-16 周）实际对应 **16 次** 日历事件，
所以入库前必须做"周次 × 星期 × 钟点"的展开。

前置条件（缺一不可，缺了就拒绝而不是猜）：
- 第 1 周起始日期（设置里配置）；
- 每行的星期、周次；
- 每行的开始/结束时间（由节次对照表补全）。

重复导入是安全的：同一 title + 同一开始时间已存在时计入 ``duplicates``，不重复插入。
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import date, datetime

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import Schedule
from ..schemas import ScheduleType
from ..utils.weeks import combine_date_time, expand_dates, parse_weeks

# 教务系统的"没排教室"占位写法：视同没有地点
UNPLACED_LOCATIONS = {"未排地点", "未安排", "待定", "无"}

# 导入时写进入库记录的来源标记，便于回溯"这条是课表解析来的"
SOURCE_KIND = "timetable"


@dataclass
class RowError:
    title: str
    reason: str


@dataclass
class ImportOutcome:
    created: int = 0
    duplicates: int = 0
    occurrences: int = 0
    skipped: list[RowError] = field(default_factory=list)

    def add_skip(self, title: str, reason: str) -> None:
        self.skipped.append(RowError(title=title, reason=reason))


def _normalize_time(value: str | None) -> str | None:
    """接受 ``08:00`` / ``8:00`` / ``08:00:00``，统一成 HH:MM。"""
    if not value:
        return None
    text = str(value).strip()
    parts = text.split(":")
    if len(parts) < 2:
        return None
    try:
        hour, minute = int(parts[0]), int(parts[1])
    except ValueError:
        return None
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        return None
    return f"{hour:02d}:{minute:02d}"


def _row_weeks(row) -> tuple[object, str | None]:
    """优先用 weeks_text 解析；没有文本时退回 week_start/week_end/parity。"""
    text = getattr(row, "weeks_text", None)
    if text:
        spec = parse_weeks(text)
        if not spec.is_empty:
            return spec, None
    start = getattr(row, "week_start", None)
    end = getattr(row, "week_end", None)
    parity = getattr(row, "week_parity", None) or "all"
    if start and end:
        spec = parse_weeks(f"{start}-{end}周" + ("(单)" if parity == "odd" else "(双)" if parity == "even" else ""))
        if not spec.is_empty:
            return spec, None
    return None, "周次信息缺失或无法解析"


def import_rows(
    db: Session,
    rows: list,
    term_start: date | None,
    *,
    type_: ScheduleType = ScheduleType.COURSE,
    remind_enabled: bool = True,
    remind_minutes: int = 15,
    source_filename: str | None = None,
    owner_key: str = "default",
) -> ImportOutcome:
    """把课表行展开并入库，返回统计信息（不抛异常，逐行记录失败原因）。"""
    outcome = ImportOutcome()
    if term_start is None:
        outcome.add_skip("（全部）", "未配置第 1 周起始日期，无法把周次换算成公历日期")
        return outcome

    # 预取本空间已有的 (title, start_time)，用于幂等判断，避免重复导入产生重复日程
    existing = {
        (title, start)
        for title, start in db.execute(
            select(Schedule.title, Schedule.start_time).where(Schedule.owner_key == owner_key)
        ).all()
    }

    for row in rows:
        title = (getattr(row, "title", "") or "").strip()
        if not title:
            outcome.add_skip("（无标题）", "课程名为空")
            continue

        start_clock = _normalize_time(getattr(row, "start_time", None))
        end_clock = _normalize_time(getattr(row, "end_time", None))
        if not start_clock or not end_clock:
            outcome.add_skip(title, "开始/结束时间待确认：请先在学期设置里填节次时间对照")
            continue

        weekday = getattr(row, "weekday", None)
        if weekday is None:
            outcome.add_skip(title, "星期待确认：原文没有标出星期几")
            continue

        # 课程表数据必须带上课地点：没有教室的课次导进日历也没法去上，
        # 这里直接跳过并说明原因，而不是生成一条"无地点"的日程。
        location = (getattr(row, "location", None) or "").strip()
        if not location or location in UNPLACED_LOCATIONS:
            outcome.add_skip(title, "上课地点待确认：原文没有可用的教室，请先补全后再导入")
            continue

        spec, reason = _row_weeks(row)
        if spec is None:
            outcome.add_skip(title, reason or "周次待确认")
            continue

        days, warning = expand_dates(spec, term_start, int(weekday))
        if warning:
            outcome.add_skip(title, warning)
            continue

        teacher = getattr(row, "teacher", None)
        teaching_class = getattr(row, "teaching_class", None)
        notes = "；".join(
            part
            for part in (
                f"教师：{teacher}" if teacher else None,
                f"教学班：{teaching_class}" if teaching_class else None,
                f"周次：{spec.label()}",
            )
            if part
        )

        for day in days:
            start_at = combine_date_time(day, start_clock)
            end_at = combine_date_time(day, end_clock)
            outcome.occurrences += 1
            if (title, start_at) in existing:
                outcome.duplicates += 1
                continue

            db.add(
                Schedule(
                    title=title,
                    type=type_,
                    start_time=start_at,
                    end_time=end_at,
                    location=location,
                    notes=notes or None,
                    remind_enabled=remind_enabled,
                    remind_minutes=remind_minutes,
                    source_filename=source_filename,
                    owner_key=owner_key,
                    extracted_by=SOURCE_KIND,
                )
            )
            existing.add((title, start_at))
            outcome.created += 1

    db.commit()
    return outcome