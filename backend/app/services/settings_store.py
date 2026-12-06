"""应用配置的读写（键值表 ``app_settings``）。

目前只承载"第 1 周起始日期"：周次 → 公历日期的换算必须有这个锚点，
而它属于用户输入，不能由程序推断（规则③）。
"""

from __future__ import annotations

import json
import re
from datetime import date

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import AppSetting

TERM_START_KEY = "term_start_date"
PERIOD_MAP_KEY = "period_map"

# "08:00" 这种带前导零的 24 小时制
_CLOCK_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
# 节次键：单个 "3" 或区段 "3-4"
_PERIOD_KEY_RE = re.compile(r"^(\d{1,2})(?:\s*-\s*(\d{1,2}))?$")


def get_value(db: Session, key: str, owner: str = "default") -> str | None:
    """读取当前空间的原始字符串值；不存在返回 None。"""
    row = db.get(AppSetting, (owner, key))
    return None if row is None else row.value


def set_value(db: Session, key: str, value: str | None, owner: str = "default") -> None:
    """写入（或覆盖）当前空间的一个配置项；空字符串按"未设置"处理。"""
    row = db.get(AppSetting, (owner, key))
    cleaned = value.strip() if isinstance(value, str) else value
    if not cleaned:
        cleaned = None
    if row is None:
        db.add(AppSetting(owner_key=owner, key=key, value=cleaned))
    else:
        row.value = cleaned
    db.commit()


def get_term_start(db: Session, owner: str = "default") -> date | None:
    """第 1 周起始日期（约定为周一）；未配置或格式非法时返回 None。"""
    raw = get_value(db, TERM_START_KEY, owner)
    if not raw:
        return None
    try:
        return date.fromisoformat(raw)
    except ValueError:
        return None


def set_term_start(db: Session, value: date | None, owner: str = "default") -> None:
    set_value(db, TERM_START_KEY, value.isoformat() if value else None, owner)


def normalize_period_map(raw: dict) -> dict[str, list[str]]:
    """校验并规范化"节次 → [开始, 结束]"对照表。

    键可以是单个节次（``"3"``）或节次区段（``"3-4"``，与课表里的"第3-4节"对应）。
    校验失败直接抛 ValueError，由上层转成 422 —— 宁可报错，也不静默丢配置。
    """
    if not isinstance(raw, dict):
        raise ValueError("period_map 必须是对象，形如 {\"3-4\": [\"10:00\", \"11:40\"]}")

    cleaned: dict[str, list[str]] = {}
    for key, value in raw.items():
        text = str(key).strip()
        if not _PERIOD_KEY_RE.match(text):
            raise ValueError(f"节次键不合法：{key!r}（应为 3 或 3-4）")
        if not isinstance(value, (list, tuple)) or len(value) != 2:
            raise ValueError(f"节次 {key} 的值应为 [开始, 结束]")
        start, end = str(value[0]).strip(), str(value[1]).strip()
        for clock in (start, end):
            if not _CLOCK_RE.match(clock):
                raise ValueError(f"时间格式应为 HH:MM，收到：{clock}")
        if start >= end:
            raise ValueError(f"节次 {key} 的结束时间必须晚于开始时间")
        cleaned[text] = [start, end]
    return cleaned


def get_period_map(db: Session, owner: str = "default") -> dict[str, list[str]]:
    """读取当前空间的节次对照表；未配置或内容损坏时返回空字典（解析时时间标待确认）。"""
    raw = get_value(db, PERIOD_MAP_KEY, owner)
    if not raw:
        return {}
    try:
        data = json.loads(raw)
        return normalize_period_map(data) if data else {}
    except (json.JSONDecodeError, ValueError):
        return {}


def set_period_map(db: Session, value: dict | None, owner: str = "default") -> None:
    if not value:
        set_value(db, PERIOD_MAP_KEY, None, owner)
        return
    cleaned = normalize_period_map(value)
    set_value(db, PERIOD_MAP_KEY, json.dumps(cleaned, ensure_ascii=False, sort_keys=True), owner)


def all_settings(db: Session, owner: str = "default") -> dict[str, str | None]:
    """导出当前空间的全部配置，便于排查。"""
    stmt = select(AppSetting).where(AppSetting.owner_key == owner)
    return {row.key: row.value for row in db.scalars(stmt)}