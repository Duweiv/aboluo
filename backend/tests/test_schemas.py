"""Pydantic 校验规则测试（JSON 契约层）。"""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

import pytest
from pydantic import ValidationError

from app.schemas import (
    MAX_REMIND_MINUTES,
    ScheduleCreate,
    ScheduleType,
    ScheduleUpdate,
    clamp_remind_minutes,
    coerce_schedule_type,
)

BASE = {
    "title": "高等数学",
    "type": "course",
    "start_time": "2025-11-17 10:00",
    "end_time": "2025-11-17 11:40",
}


def test_accepts_chinese_datetime_strings():
    schedule = ScheduleCreate(**BASE)
    assert schedule.start_time == datetime(2025, 11, 17, 10, 0)
    assert schedule.type is ScheduleType.COURSE
    assert schedule.duration_minutes == 100
    assert schedule.type_label == "课程"


def test_remind_at_computed_from_start():
    schedule = ScheduleCreate(**{**BASE, "remind_minutes": 15})
    assert schedule.remind_at == datetime(2025, 11, 17, 9, 45)


def test_remind_at_none_when_disabled():
    schedule = ScheduleCreate(**{**BASE, "remind_enabled": False})
    assert schedule.remind_at is None


def test_end_must_be_after_start():
    with pytest.raises(ValidationError) as exc_info:
        ScheduleCreate(**{**BASE, "end_time": "2025-11-17 09:00"})
    assert "结束时间必须晚于开始时间" in str(exc_info.value)


def test_equal_times_rejected():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "end_time": BASE["start_time"]})


def test_duration_limit():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "end_time": "2026-01-17 11:40"})


def test_extra_field_forbidden():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "unknown_field": 1})


def test_title_whitespace_cleaned():
    schedule = ScheduleCreate(**{**BASE, "title": "  数据   结构  "})
    assert schedule.title == "数据 结构"


def test_blank_title_rejected():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "title": "   "})


def test_remind_minutes_bounds():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "remind_minutes": -1})
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "remind_minutes": MAX_REMIND_MINUTES + 1})


def test_invalid_type_rejected():
    with pytest.raises(ValidationError):
        ScheduleCreate(**{**BASE, "type": "不存在的类型"})


def test_datetime_with_timezone_converted_to_local():
    moment = datetime(2025, 11, 17, 2, 0, tzinfo=timezone.utc)  # UTC 02:00 = 北京 10:00
    schedule = ScheduleCreate(**{**BASE, "start_time": moment, "end_time": "2025-11-17 11:40"})
    assert schedule.start_time == datetime(2025, 11, 17, 10, 0)


def test_update_partial_validation():
    update = ScheduleUpdate(start_time="2025-11-18 09:00")
    assert update.fields_set() == {"start_time"}
    with pytest.raises(ValidationError):
        ScheduleUpdate(start_time="2025-11-18 09:00", end_time="2025-11-18 08:00")


def test_coerce_type_aliases():
    assert coerce_schedule_type("课程") is ScheduleType.COURSE
    assert coerce_schedule_type("作业") is ScheduleType.HOMEWORK
    assert coerce_schedule_type("未知") is ScheduleType.OTHER
    assert coerce_schedule_type(None) is ScheduleType.TASK


def test_clamp_remind_minutes():
    assert clamp_remind_minutes("45") == 45
    assert clamp_remind_minutes(99999) == MAX_REMIND_MINUTES
    assert clamp_remind_minutes(-5) == 0
    assert clamp_remind_minutes("abc", fallback=15) == 15


def test_naive_vs_aware_mixed_input():
    """结束时间用带时区的写法时，也要和开始时间在同一时区比较。"""
    start = datetime(2025, 11, 17, 10, 0, tzinfo=timezone(timedelta(hours=8)))
    schedule = ScheduleCreate(**{**BASE, "start_time": start})
    assert schedule.start_time == datetime(2025, 11, 17, 10, 0)