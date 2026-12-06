"""ICS（iCalendar, RFC 5545）导出。

只实现本项目需要的子集：VCALENDAR + VEVENT + VALARM。
参考规范：RFC 5545 https://datatracker.ietf.org/doc/html/rfc5545
参考实现逻辑（JS）：https://github.com/adamgibbons/ics （MIT）——处理了转义、折行、DTSTAMP 等细节。

实现要点：
1. 所有行以 CRLF 结尾；
2. 单行超过 75 字节按 UTF-8 字符边界折行，续行以一个空格开头；
3. 文本字段需转义 ``\\ ; ,`` 与换行；
4. 时间使用"本地浮动时间"（不带 Z、不带 TZID），配合 X-WR-TIMEZONE 提示客户端，
   这样手机/网页导入后不会因为时区转换把 08:00 变成别的时刻；
5. 每条日程生成一个 VALARM，触发时间 = 开始时间 - 提前提醒分钟数。
"""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Iterable, Sequence

from ..config import get_settings
from ..models import Schedule
from ..schemas import TYPE_LABELS, ScheduleType

PRODID = "-//ScheduleExtract//Chinese Schedule Extractor//CN"
LINE_LIMIT = 75  # RFC 5545 规定每行不超过 75 个八位组


def escape_text(value: str) -> str:
    """转义 ICS 文本字段中的特殊字符。"""
    return (
        str(value)
        .replace("\\", "\\\\")
        .replace(";", "\\;")
        .replace(",", "\\,")
        .replace("\r\n", "\\n")
        .replace("\n", "\\n")
        .replace("\r", "\\n")
    )


def fold_line(line: str) -> str:
    """按 UTF-8 字节数折行（不切断多字节字符），返回可直接写入的行。"""
    encoded = line.encode("utf-8")
    if len(encoded) <= LINE_LIMIT:
        return line

    chunks: list[str] = []
    current: list[str] = []
    current_bytes = 0
    limit = LINE_LIMIT
    for char in line:
        char_bytes = len(char.encode("utf-8"))
        if current_bytes + char_bytes > limit:
            chunks.append("".join(current))
            current = []
            current_bytes = 0
            limit = LINE_LIMIT - 1  # 续行开头有一个空格，占 1 字节
        current.append(char)
        current_bytes += char_bytes
    if current:
        chunks.append("".join(current))
    return "\r\n ".join(chunks)


def _fmt_local(moment: datetime) -> str:
    """本地浮动时间格式：20251120T080000。"""
    return moment.strftime("%Y%m%dT%H%M%S")


def _fmt_utc(moment: datetime) -> str:
    """UTC 时间格式：20251120T000000Z。"""
    return moment.astimezone(timezone.utc).strftime("%Y%m%dT%H%M%SZ")


def _duration(minutes: int) -> str:
    """把分钟数转成 RFC 5545 的 DURATION 值，如 -PT30M / -P1D / -P1DT2H30M。"""
    minutes = max(0, int(minutes))
    days, remainder = divmod(minutes, 24 * 60)
    hours, mins = divmod(remainder, 60)
    parts = ["-P"]
    if days:
        parts.append(f"{days}D")
    if hours or mins:
        parts.append("T")
        if hours:
            parts.append(f"{hours}H")
        if mins:
            parts.append(f"{mins}M")
    if len(parts) == 1:  # 0 分钟
        parts.append("T0M")
    return "".join(parts)


def _uid(schedule: Schedule) -> str:
    """稳定的 UID：同一条日程重复导出时不会在日历里产生重复项。"""
    stamp = schedule.created_at.strftime("%Y%m%d%H%M%S") if schedule.created_at else "0"
    return f"schedule-{schedule.id}-{stamp}@schedule-extract.local"


def _event_lines(schedule: Schedule, *, now: datetime) -> list[str]:
    """构造单个 VEVENT 的所有内容行（未折行）。"""
    label = TYPE_LABELS.get(ScheduleType(schedule.type), schedule.type)
    summary = schedule.title
    description_parts: list[str] = []
    if schedule.location:
        description_parts.append(f"地点：{schedule.location}")
    description_parts.append(f"类型：{label}")
    if schedule.notes:
        description_parts.append(schedule.notes)
    if schedule.source_filename:
        description_parts.append(f"来源：{schedule.source_filename}")
    description = "\n".join(description_parts) or label

    lines = [
        "BEGIN:VEVENT",
        f"UID:{_uid(schedule)}",
        f"DTSTAMP:{_fmt_utc(now)}",
        f"DTSTART:{_fmt_local(schedule.start_time)}",
        f"DTEND:{_fmt_local(schedule.end_time)}",
        f"SUMMARY:{escape_text(summary)}",
        f"DESCRIPTION:{escape_text(description)}",
        f"CATEGORIES:{escape_text(label)}",
        "STATUS:CONFIRMED",
        "TRANSP:OPAQUE",
        "SEQUENCE:0",
        f"CREATED:{_fmt_utc(schedule.created_at)}",
        f"LAST-MODIFIED:{_fmt_utc(schedule.updated_at)}",
    ]
    if schedule.location:
        lines.append(f"LOCATION:{escape_text(schedule.location)}")

    if schedule.remind_enabled:
        trigger = _duration(schedule.remind_minutes)
        alarm_desc = f"提醒：{summary}（{label}）将在 {schedule.remind_minutes} 分钟后开始"
        if schedule.location:
            alarm_desc += f"，地点：{schedule.location}"
        lines.extend(
            [
                "BEGIN:VALARM",
                "ACTION:DISPLAY",
                f"DESCRIPTION:{escape_text(alarm_desc)}",
                f"TRIGGER:{trigger}",
                "X-WR-ALARMUID:" + _uid(schedule) + "-alarm",
                "END:VALARM",
            ]
        )

    lines.append("END:VEVENT")
    return lines


def build_calendar(
    schedules: Sequence[Schedule],
    *,
    calendar_name: str = "我的日程",
    now: datetime | None = None,
) -> str:
    """生成完整 ICS 文本（已折行，CRLF 分隔）。"""
    settings = get_settings()
    generated = (now or datetime.now(timezone.utc)).astimezone(timezone.utc)

    lines: list[str] = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        f"PRODID:{PRODID}",
        "CALSCALE:GREGORIAN",
        "METHOD:PUBLISH",
        f"X-WR-CALNAME:{escape_text(calendar_name)}",
        f"X-WR-TIMEZONE:{settings.tz_name}",
        "X-WR-CALDESC:由文本日程提取系统导出的日程",
    ]

    for schedule in schedules:
        lines.extend(_event_lines(schedule, now=generated))

    lines.append("END:VCALENDAR")
    folded = [fold_line(line) for line in lines]
    return "\r\n".join(folded) + "\r\n"


def build_calendar_bytes(schedules: Iterable[Schedule], *, calendar_name: str = "我的日程") -> bytes:
    """导出为 UTF-8 字节串（HTTP 响应体）。"""
    return build_calendar(list(schedules), calendar_name=calendar_name).encode("utf-8")