"""周次文本解析（课表专用）。

支持的写法（均按"第 N 周"语义，不臆造日期）：

* ``1-16周``        连续开课
* ``1,3,5周``       指定周开课
* ``2-16双周``      偶数周
* ``1-15单周``      奇数周
* ``6-10周(双)``    括号形式的单双标记（教务系统常见）
* ``第1-16周``      带"第"字

解析结果只包含"周次集合 + 单双 + 起止周"，**不包含任何公历日期**；
日期换算统一由 :func:`expand_dates` 用调用方给出的第 1 周起始日期完成，
避免在缺少基准日期时猜测。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta

# 周次上限：一个学期不会超过 30 周，超出视为解析异常
MAX_WEEK = 30

# 归一化用：全角字符与各种连接符
_TRANSLATE = str.maketrans(
    {
        "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
        "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
        "（": "(", "）": ")", "，": ",", "－": "-", "—": "-", "–": "-",
        "~": "-", "～": "-", "至": "-", "、": ",",
    }
)

_NUMBER_PART = re.compile(r"(\d+(?:\s*[-,]\s*\d+)*)\s*(?:[单双]\s*)?周")
_PARITY_HINT = re.compile(r"[\(（]?\s*(单|双)\s*周?\s*[\)）]?|(?:单|双)周")


@dataclass(frozen=True)
class WeekSpec:
    """一门课的周次信息。"""

    weeks: tuple[int, ...] = field(default_factory=tuple)
    start: int | None = None
    end: int | None = None
    # all / odd / even
    parity: str = "all"
    # 归一化后的原文（保留给界面展示与核对）
    text: str = ""

    @property
    def is_empty(self) -> bool:
        return not self.weeks

    @property
    def parity_label(self) -> str:
        return {"all": "每周", "odd": "单周", "even": "双周"}[self.parity]

    def label(self) -> str:
        """人类可读的周次描述，如 ``第1-16周`` / ``第2,4,6周`` / ``第2-16周(双)``。"""
        if not self.weeks:
            return "周次【待确认】"
        contiguous = self.weeks == tuple(range(self.weeks[0], self.weeks[-1] + 1))
        # 单双周是等差数列，用"起始-结束"表达更紧凑
        step_two = self.weeks == tuple(range(self.weeks[0], self.weeks[-1] + 1, 2))
        if (contiguous or (self.parity != "all" and step_two)) and len(self.weeks) > 2:
            body = f"第{self.weeks[0]}-{self.weeks[-1]}周"
        elif len(self.weeks) == 1:
            body = f"第{self.weeks[0]}周"
        else:
            body = "第" + ",".join(str(week) for week in self.weeks) + "周"
        if self.parity == "all":
            return body
        return f"{body}({'单' if self.parity == 'odd' else '双'})"


def _detect_parity(raw: str) -> str:
    """识别单双周标记，返回 all / odd / even。"""
    if re.search(r"[\(（]\s*双\s*[\)）]|双周", raw):
        return "even"
    if re.search(r"[\(（]\s*单\s*[\)）]|单周", raw):
        return "odd"
    return "all"


def parse_weeks(raw: str | None) -> WeekSpec:
    """把周次文本解析成 :class:`WeekSpec`；无法识别时返回空 spec（不猜）。"""
    if not raw:
        return WeekSpec()
    text = raw.translate(_TRANSLATE).strip()
    parity = _detect_parity(text)

    match = _NUMBER_PART.search(text)
    if match is None:
        # 只有 "单周/双周" 没有数字时无法确定范围
        return WeekSpec(parity=parity, text=text)

    weeks: set[int] = set()
    for chunk in match.group(1).split(","):
        chunk = chunk.strip()
        if not chunk:
            continue
        if "-" in chunk:
            left, _, right = chunk.partition("-")
            try:
                lo, hi = int(left), int(right)
            except ValueError:
                continue
            if lo > hi:
                lo, hi = hi, lo
            weeks.update(range(lo, hi + 1))
        else:
            try:
                weeks.add(int(chunk))
            except ValueError:
                continue

    weeks = {week for week in weeks if 1 <= week <= MAX_WEEK}
    if parity == "even":
        weeks = {week for week in weeks if week % 2 == 0}
    elif parity == "odd":
        weeks = {week for week in weeks if week % 2 == 1}

    ordered = tuple(sorted(weeks))
    return WeekSpec(
        weeks=ordered,
        start=ordered[0] if ordered else None,
        end=ordered[-1] if ordered else None,
        parity=parity,
        text=text,
    )


def week_date(term_start: date, week: int, weekday: int) -> date:
    """第 1 周起始日（约定为周一）+ 周次 + 星期 → 具体日期。

    ``weekday`` 用 1=周一 … 7=周日。
    """
    return term_start + timedelta(days=(week - 1) * 7 + (weekday - 1))


def expand_dates(
    spec: WeekSpec,
    term_start: date | None,
    weekday: int | None,
) -> tuple[list[date], str | None]:
    """展开成具体日期列表；缺少基准日期或星期时返回 ``([], 提示)``，绝不猜测。"""
    if spec.is_empty:
        return [], "周次信息缺失或无法解析"
    if term_start is None:
        return [], "未配置第 1 周起始日期，无法换算公历日期"
    if weekday is None:
        return [], "缺少星期信息，无法换算公历日期"
    if weekday < 1 or weekday > 7:
        return [], f"星期取值非法：{weekday}"
    return [week_date(term_start, week, weekday) for week in spec.weeks], None


def combine_date_time(day: date, clock: str) -> datetime:
    """把 ``2026-03-02`` 与 ``08:00`` 合成朴素 datetime。"""
    hour, minute = (int(part) for part in clock.split(":")[:2])
    return datetime(day.year, day.month, day.day, hour, minute)