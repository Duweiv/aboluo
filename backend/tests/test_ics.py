"""ICS 导出测试：转义、折行、CRLF、VALARM。"""

from __future__ import annotations

from datetime import datetime, timezone

from app.models import Schedule
from app.services.ics import build_calendar, escape_text, fold_line


def _make_schedule(**overrides) -> Schedule:
    payload = {
        "id": 1,
        "title": "高等数学",
        "type": "course",
        "start_time": datetime(2025, 11, 17, 10, 0),
        "end_time": datetime(2025, 11, 17, 11, 40),
        "location": "教学楼A301",
        "notes": "张老师;带计算器",
        "remind_enabled": True,
        "remind_minutes": 15,
        "extracted_by": "heuristic",
        "source_snippet": None,
        "source_filename": None,
        "created_at": datetime(2025, 11, 16, 12, 0),
        "updated_at": datetime(2025, 11, 16, 12, 0),
    }
    payload.update(overrides)
    return Schedule(**payload)


def test_escape_special_characters():
    assert escape_text("a,b;c\\d\ne") == "a\\,b\\;c\\\\d\\ne"


def test_fold_long_line_keeps_utf8_intact():
    line = "SUMMARY:" + "很长的中文标题" * 10
    folded = fold_line(line)
    for segment in folded.split("\r\n"):
        assert len(segment.encode("utf-8")) <= 75
    # 去掉折行后应与原文一致
    assert folded.replace("\r\n ", "") == line


def test_calendar_structure_and_crlf():
    ics = build_calendar([_make_schedule()], now=datetime(2025, 11, 16, 1, 0, tzinfo=timezone.utc))
    assert ics.startswith("BEGIN:VCALENDAR\r\n")
    assert ics.endswith("END:VCALENDAR\r\n")
    assert "\n" not in ics.replace("\r\n", "")  # 不存在裸 LF
    assert "VERSION:2.0" in ics
    assert "X-WR-TIMEZONE:Asia/Shanghai" in ics


def _unfold(ics: str) -> str:
    """还原折叠行，便于对内容做断言。"""
    return ics.replace("\r\n ", "")


def test_event_fields():
    ics = _unfold(build_calendar([_make_schedule()]))
    assert "BEGIN:VEVENT" in ics and "END:VEVENT" in ics
    assert "DTSTART:20251117T100000" in ics
    assert "DTEND:20251117T114000" in ics
    assert "SUMMARY:高等数学" in ics
    assert "LOCATION:教学楼A301" in ics
    # 备注中的分号、逗号需要转义
    assert "张老师\\;带计算器" in ics
    assert "CATEGORIES:课程" in ics


def test_alarm_trigger_matches_remind_minutes():
    ics = build_calendar([_make_schedule(remind_minutes=15)])
    assert "BEGIN:VALARM" in ics
    assert "TRIGGER:-PT15M" in ics


def test_no_alarm_when_reminder_disabled():
    ics = build_calendar([_make_schedule(remind_enabled=False)])
    assert "BEGIN:VALARM" not in ics


def test_alarm_for_one_day_before():
    ics = build_calendar([_make_schedule(remind_minutes=1440)])
    assert "TRIGGER:-P1D" in ics


def test_uid_is_stable_for_same_schedule():
    schedule = _make_schedule()
    first = build_calendar([schedule])
    second = build_calendar([schedule])
    uid_line = [line for line in first.split("\r\n") if line.startswith("UID:")][0]
    assert uid_line in second
    assert uid_line.endswith("@schedule-extract.local")


def test_multiline_notes_escaped_not_broken():
    ics = build_calendar([_make_schedule(notes="第一行\n第二行")])
    assert "第一行\\n第二行" in ics