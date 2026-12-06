"""活动类日程的名称与地点提取。

需求原文：提取活动时**同步提取活动名称**，不能只剩一个"活动"标签；
课程/活动的上课地点也要一起抽出来，不要留在标题里。
"""

from __future__ import annotations

from datetime import date

import pytest

from app.services.heuristics import extract_with_rules

BASE = date(2026, 10, 1)


def _one(text: str):
    drafts, _warnings = extract_with_rules(text, base_date=BASE)
    assert drafts, f"没能提取出日程：{text}"
    return drafts[0]


@pytest.mark.parametrize(
    ("text", "title", "location"),
    [
        # "【活动】" 只是类型标签，不是名称
        ("【活动】10月22日 15:00 秋季运动会开幕式 操场", "秋季运动会开幕式", "操场"),
        # "活动：" 前缀要去掉，名称要留下
        ("活动：社团招新 10月21日 14:00-16:00 大学生活动中心", "社团招新", "大学生活动中心"),
        # 空格分隔的类型词同样要去掉
        ("活动 心理沙龙 10月25日 16:00 图书馆报告厅", "心理沙龙", "图书馆报告厅"),
        # 名称在时间前面的普通写法
        ("举办迎新晚会 10月20日 19:00 地点：大学生活动中心", "举办迎新晚会", "大学生活动中心"),
    ],
)
def test_activity_name_and_location(text: str, title: str, location: str) -> None:
    draft = _one(text)
    assert draft.type == "activity"
    assert draft.title == title
    assert draft.location == location


def test_yundonghui_is_activity_not_task() -> None:
    """"运动会"不含"活动"二字，也要判成活动类型并保留名称。"""
    draft = _one("运动会 10月24日 8:00-12:00 操场")
    assert draft.type == "activity"
    assert draft.title == "运动会"


def test_activity_without_location_is_not_fabricated() -> None:
    """原文没写地点就不许编一个，location 保持 None。"""
    draft = _one("10月26日 9:00 班会")
    assert draft.title == "班会"
    assert draft.location is None


@pytest.mark.parametrize(
    ("text", "title"),
    [
        # 标签写在名字前面
        ("活动名称：迎新晚会 10月20日 19:00 大学生活动中心", "迎新晚会"),
        # 名字被方括号包住
        ("10月20日 19:00 【迎新晚会】 大学生活动中心", "迎新晚会"),
        # 多行通知：主行只有时间，名字在另一行
        ("活动通知\n时间：10月20日 19:00\n地点：大学生活动中心\n名称：迎新晚会", "迎新晚会"),
        # 日期与时刻紧贴，删日期后不能残留"日"
        ("10月20日19:00举办迎新晚会，地点：大学生活动中心", "举办迎新晚会"),
        # "兹定于…在…举办" 句式
        ("兹定于10月20日19:00在大学生活动中心举办迎新晚会", "举办迎新晚会"),
        # 破折号分隔
        ("迎新晚会——10月20日 19:00——大学生活动中心", "迎新晚会"),
    ],
)
def test_activity_name_variants(text: str, title: str) -> None:
    assert _one(text).title == title


# 真实校园通知：标题在最上面一段，时间地点是小节下的属性行，还带 emoji 和复制乱码
NOTICE = """📚12·5国际志愿者日主题活动通知

🎉山东师范大学12·5国际志愿者日趣味志愿活动正式开启！
欢迎全校志愿者积极参与！őő

一、活动基本信息ĦĦ
🕑活动时间：2026年12月5日（周六）9:00—12:00 
📍活动地点：图书馆北门天颐广场
👥活动对象：全校学生

二、活动整体安排ţţ
1. 本次活动共设置八个趣味闯关项目，分区开展、有序进行。
"""


def test_real_notice_picks_headline_as_activity_name() -> None:
    """标题在多行通知的第一段时，不能把"活动时间"当成活动名。"""
    drafts, _ = extract_with_rules(NOTICE, base_date=date(2026, 11, 30))
    assert len(drafts) == 1
    draft = drafts[0]
    assert draft.type == "activity"
    assert draft.title == "12·5国际志愿者日主题活动"
    assert draft.start_time.startswith("2026-12-05 09:00")
    assert draft.location == "图书馆北门天颐广场"
    # emoji、乱码字母、小节标题都不能混进标题和备注
    for junk in ("🕑", "📍", "👥", "Ħ", "ţ", "ő", "一、活动基本信息"):
        assert junk not in (draft.title or "")
        assert junk not in (draft.notes or "")