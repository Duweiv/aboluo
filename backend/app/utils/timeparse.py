"""时间解析/归一化工具。

大模型或用户可能给出各种格式的时间字符串（"2025-11-20 08:00"、"2025/11/20 8点"、
"11月20日 14:30"、带 Z 或 +08:00 的 ISO 串、Unix 时间戳等）。
这里统一收敛成"本地时区的朴素 datetime"，因为 SQLite 与 ICS 导出都按本地时间处理。
"""

from __future__ import annotations

import re
from datetime import date, datetime, time, timedelta, timezone
from typing import Any

from ..config import get_settings

try:  # Python 3.9+ 才有 zoneinfo；低版本退化到固定 +08:00
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover
    ZoneInfo = None  # type: ignore[assignment]

# 常见日期时间格式，按"先具体后宽松"的顺序尝试
_DATETIME_FORMATS = (
    "%Y-%m-%d %H:%M:%S",
    "%Y-%m-%d %H:%M",
    "%Y-%m-%dT%H:%M:%S",
    "%Y-%m-%dT%H:%M",
    "%Y/%m/%d %H:%M:%S",
    "%Y/%m/%d %H:%M",
    "%Y.%m.%d %H:%M",
    "%Y年%m月%d日 %H:%M",
    "%Y年%m月%d日%H时%M分",
    "%Y%m%d%H%M",
    "%Y-%m-%d",
    "%Y/%m/%d",
    "%Y年%m月%d日",
)

_NUM_RE = re.compile(r"^\d+(\.\d+)?$")


def _local_tz():
    """返回配置的本地时区对象；zoneinfo 不可用时退化为固定 UTC+8。"""
    if ZoneInfo is None:
        return timezone(timedelta(hours=8))
    try:
        return ZoneInfo(get_settings().tz_name)
    except Exception:  # pragma: no cover - 时区名非法时兜底
        return timezone(timedelta(hours=8))


def to_local_naive(value: datetime) -> datetime:
    """把任意 datetime 归一化为本地时区的朴素时间。

    * 带时区（aware）→ 转换到本地时区后去掉 tzinfo；
    * 不带时区（naive）→ 视为已经是本地时间，原样返回。
    """
    if value.tzinfo is not None:
        return value.astimezone(_local_tz()).replace(tzinfo=None)
    return value


def parse_datetime_flexible(value: Any) -> datetime | None:
    """尽力把任意输入解析成朴素 datetime；失败返回 None（由调用方决定如何处理）。"""
    if value is None or value == "":
        return None

    if isinstance(value, datetime):
        return to_local_naive(value)
    if isinstance(value, date):
        return datetime.combine(value, time(0, 0))
    if isinstance(value, (int, float)):
        # 兼容毫秒 / 秒级时间戳
        ts = float(value)
        if ts > 1e11:
            ts /= 1000.0
        return to_local_naive(datetime.fromtimestamp(ts, tz=timezone.utc))

    text = str(value).strip()
    if not text:
        return None

    # 纯数字：可能是时间戳
    if _NUM_RE.match(text):
        try:
            return parse_datetime_flexible(float(text))
        except (OverflowError, OSError, ValueError):
            return None

    # ISO 8601（含 Z / 偏移量），Python 3.11+ 的 fromisoformat 支持较全
    iso_candidate = text.replace("Z", "+00:00").replace("z", "+00:00")
    try:
        return to_local_naive(datetime.fromisoformat(iso_candidate))
    except ValueError:
        pass

    for fmt in _DATETIME_FORMATS:
        try:
            return datetime.strptime(text, fmt)
        except ValueError:
            continue

    # 中文/英文混排的兜底：抽取 年-月-日 与 时:分
    m = re.search(
        r"(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?"
        r"(?:\s*[T\s]?\s*(\d{1,2})\s*[:：时点]\s*(\d{1,2})?\s*分?)?",
        text,
    )
    if m:
        year, month, day = int(m.group(1)), int(m.group(2)), int(m.group(3))
        hour = int(m.group(4) or 0)
        minute = int(m.group(5) or 0)
        try:
            return datetime(year, month, day, hour, minute)
        except ValueError:
            return None
    return None


def parse_hhmm(text: str) -> time | None:
    """解析 "8:00" / "08:00" / "8点" / "8点半" / "下午2:30" 这类时刻。"""
    if not text:
        return None
    raw = str(text).strip()
    pm = bool(re.search(r"下午|晚上|pm|PM", raw))
    am = bool(re.search(r"上午|早上|凌晨|am|AM", raw))

    m = re.search(r"(\d{1,2})\s*[:：时点]\s*(\d{1,2})?\s*分?", raw)
    if not m:
        return None
    hour = int(m.group(1))
    minute = int(m.group(2) or 0)
    if "半" in raw and minute == 0:
        minute = 30
    if pm and hour < 12:
        hour += 12
    if am and hour == 12:
        hour = 0
    if hour > 23 or minute > 59:
        return None
    return time(hour, minute)


def combine(day: date, moment: time) -> datetime:
    """日期 + 时刻 → datetime（便于阅读的包装函数）。"""
    return datetime.combine(day, moment)