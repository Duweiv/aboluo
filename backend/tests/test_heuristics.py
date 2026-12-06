"""规则提取器测试：用固定基准日期，验证中文时间的解析结果。"""

from __future__ import annotations

from datetime import date

import pytest

from app.services.heuristics import extract_with_rules

BASE = date(2025, 11, 17)  # 2025-11-17 是星期一

SAMPLE = """关于第十二周教学与作业安排的通知

【课程安排】
高等数学A 周一 第3-4节 教学楼A301 张老师
大学英语 周二 第1-2节 外语楼B204
计算机组成原理 周三 第5-6节 实验楼C102

【作业与实验】
操作系统作业3：进程调度算法实现，截止 11月20日 23:59，提交到学习通。
数据结构实验报告2 截止时间：2025-11-22 18:00，需要提交源码和实验报告。
计算机网络 预习报告，下周一上课前提交，地点：教学楼A205。

【考试与活动】
期中考试：计算机组成原理，2025年11月25日 14:00-16:00，地点：教学楼A301。
下周三 19:00-20:30 在图书馆报告厅 参加 ACM 宣讲会，可携带电脑。
本周五下午 15:30 班会，教室 B301，讨论选课事宜。
"""


def _find(drafts, keyword):
    for draft in drafts:
        if keyword in draft.title:
            return draft
    raise AssertionError(f"未找到标题包含 {keyword!r} 的日程，实际：{[d.title for d in drafts]}")


def test_extract_course_with_period_range():
    drafts, warnings = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "高等数学")
    assert draft.type == "course"
    # 第3-4节 → 10:00 ~ 11:40
    assert draft.start_time == "2025-11-17 10:00"
    assert draft.end_time == "2025-11-17 11:40"
    assert draft.location == "教学楼A301"


def test_extract_weekday_and_location():
    drafts, _ = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "大学英语")
    assert draft.start_time.startswith("2025-11-18 08:00")  # 周二第1-2节
    assert draft.location == "外语楼B204"


def test_extract_deadline_becomes_end_time():
    drafts, _ = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "操作系统作业3")
    assert draft.type == "homework"
    # 截止时间作为结束时间，向前 30 分钟
    assert draft.end_time == "2025-11-20 23:59"
    assert draft.start_time == "2025-11-20 23:29"
    assert draft.remind_minutes == 1440


def test_extract_absolute_datetime_range():
    drafts, _ = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "期中考试")
    assert draft.type == "exam"
    assert draft.start_time == "2025-11-25 14:00"
    assert draft.end_time == "2025-11-25 16:00"


def test_extract_next_week_and_activity():
    drafts, warnings = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "宣讲会")
    assert draft.type == "activity"
    assert draft.start_time == "2025-11-26 19:00"
    assert draft.end_time == "2025-11-26 20:30"
    assert draft.location == "图书馆报告厅"


def test_extract_this_friday_afternoon():
    drafts, _ = extract_with_rules(SAMPLE, base_date=BASE)
    draft = _find(drafts, "班会")
    assert draft.type == "activity"
    assert draft.start_time == "2025-11-21 15:30"
    assert draft.location == "B301"


def test_items_are_complete_and_ordered_ranges():
    drafts, _ = extract_with_rules(SAMPLE, base_date=BASE)
    assert len(drafts) >= 8
    for draft in drafts:
        assert draft.title.strip(), "标题不能为空"
        assert draft.start_time < draft.end_time


def test_text_without_time_is_skipped_with_warning():
    drafts, warnings = extract_with_rules("请大家按时完成课程设计，注意安全。", base_date=BASE)
    assert drafts == []
    assert any("未识别" in w or "跳过" in w for w in warnings)


def test_weekly_course_warns_about_recurrence():
    drafts, warnings = extract_with_rules("每周一 8:00-9:40 高等数学 教学楼A301", base_date=BASE)
    assert len(drafts) == 1
    assert any("每周" in w for w in warnings)


def test_single_time_gets_default_duration():
    drafts, _ = extract_with_rules("2025-11-20 14:00 小组会议", base_date=BASE)
    draft = drafts[0]
    assert draft.type == "activity"
    assert draft.start_time == "2025-11-20 14:00"
    assert draft.end_time == "2025-11-20 15:30"  # 活动默认 90 分钟


@pytest.mark.parametrize(
    "text,expected_date,expected_start",
    [
        ("明天 10:00 交实验报告", "2025-11-18", "10:00"),
        ("后天 14:00 开会", "2025-11-19", "14:00"),
        ("2025/12/1 09:30 课程设计答辩", "2025-12-01", "09:30"),
        ("12月3日 下午2点 比赛", "2025-12-03", "14:00"),
    ],
)
def test_relative_dates(text, expected_date, expected_start):
    drafts, _ = extract_with_rules(text, base_date=BASE)
    assert drafts, f"未能解析：{text}"
    assert drafts[0].start_time.startswith(expected_date)
    assert expected_start in drafts[0].start_time