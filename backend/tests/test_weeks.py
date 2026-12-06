"""周次解析与日期换算的单元测试。

覆盖规则①的三种写法，并确认"缺基准日期时不臆造日期"。
"""

from __future__ import annotations

from datetime import date

import pytest

from app.utils.weeks import expand_dates, parse_weeks, week_date


@pytest.mark.parametrize(
    ("raw", "weeks", "parity"),
    [
        ("1-16周", tuple(range(1, 17)), "all"),
        ("1,3,5周", (1, 3, 5), "all"),
        ("2-16双周", tuple(range(2, 17, 2)), "even"),
        ("1-15单周", tuple(range(1, 16, 2)), "odd"),
        ("6-10周(双)", (6, 8, 10), "even"),
        ("12-16周(双)", (12, 14, 16), "even"),
        ("第1-16周", tuple(range(1, 17)), "all"),
        ("1~8周", tuple(range(1, 9)), "all"),
        ("１－４周", (1, 2, 3, 4), "all"),
    ],
)
def test_parse_weeks(raw: str, weeks: tuple[int, ...], parity: str) -> None:
    spec = parse_weeks(raw)
    assert spec.weeks == weeks
    assert spec.parity == parity
    assert spec.start == weeks[0]
    assert spec.end == weeks[-1]


def test_parse_weeks_empty_when_no_number() -> None:
    """只有"单周/双周"没有数字时，范围无从判断，返回空集合而不是猜一个范围。"""
    spec = parse_weeks("双周")
    assert spec.is_empty
    assert spec.parity == "even"


def test_parse_weeks_ignores_absurd_numbers() -> None:
    spec = parse_weeks("1-99周")
    assert spec.weeks[-1] <= 30


def test_week_date_uses_monday_anchor() -> None:
    term_start = date(2026, 3, 2)  # 周一
    assert week_date(term_start, 1, 1) == date(2026, 3, 2)
    assert week_date(term_start, 1, 7) == date(2026, 3, 8)
    assert week_date(term_start, 2, 1) == date(2026, 3, 9)
    assert week_date(term_start, 16, 4) == date(2026, 6, 18)


def test_expand_dates_without_term_start_returns_warning() -> None:
    """规则③：缺少基准日期时不能编造日期，必须返回提示。"""
    dates, warning = expand_dates(parse_weeks("1-4周"), None, 3)
    assert dates == []
    assert warning is not None and "第 1 周" in warning


def test_expand_dates_without_weekday_returns_warning() -> None:
    dates, warning = expand_dates(parse_weeks("1-4周"), date(2026, 3, 2), None)
    assert dates == []
    assert warning is not None and "星期" in warning


def test_expand_dates_even_weeks_only() -> None:
    dates, warning = expand_dates(parse_weeks("2-16双周"), date(2026, 3, 2), 3)
    assert warning is None
    # 第 2 周周三 = 3-02 + 7 + 2 = 3-11；第 4 周 = 3-25
    assert dates[0] == date(2026, 3, 11)
    assert dates[1] == date(2026, 3, 25)
    assert len(dates) == 8


def test_label_is_human_readable() -> None:
    assert parse_weeks("1-16周").label() == "第1-16周"
    assert parse_weeks("1,3,5周").label() == "第1,3,5周"
    assert parse_weeks("2-8双周").label() == "第2-8周(双)"