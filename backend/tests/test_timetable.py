"""课表 PDF 解析器的单元测试。

不依赖真实 PDF：直接喂"某一列拼好的文本"，验证切课、字段抽取、
待确认标注这些纯逻辑；列坐标计算单独测。
"""

from __future__ import annotations

from app.services.timetable import (
    TimetableRow,
    _clean_name,
    _column_bounds,
    _column_of,
    _cut_detail,
    _parse_detail,
    _parse_free_course,
    _split_courses,
)

# 教务系统里一列（同一天）拼接后的典型文本
THURSDAY_COLUMN = (
    "综合学术英语(新理工)★"
    "(1-2节)1-16周/校区:长清湖校区/场地:文渊楼C座407/教师:赵德杰/"
    "教学班:(2026-2027-1)-050000031-02/教学班组成:2025/考核方式:考试/学分:2.0"
    "离散数学★"
    "(3-4节)1-16周/校区:长清湖校区/场地:文渊楼C座129/教师:高波/"
    "教学班:(2026-2027-1)-111001072-03/教学班组成:计工本2501;计工本2502/学分:4.0"
)


def test_split_courses_returns_name_and_periods() -> None:
    courses = _split_courses(THURSDAY_COLUMN)
    assert [item[0] for item in courses] == ["综合学术英语(新理工)", "离散数学"]
    assert [(item[1], item[2]) for item in courses] == [(1, 2), (3, 4)]


def test_parse_detail_fills_weeks_location_teacher() -> None:
    _name, _start, _end, detail = _split_courses(THURSDAY_COLUMN)[0]
    row = TimetableRow(title="综合学术英语(新理工)")
    _parse_detail(detail, row)
    assert row.weeks_text == "1-16周"
    assert row.week_start == 1 and row.week_end == 16 and row.week_parity == "all"
    assert row.location == "文渊楼C座407"
    assert row.teacher == "赵德杰"
    assert row.campus == "长清湖校区"


def test_even_week_course_is_detected() -> None:
    text = (
        "计算机组成原理★"
        "(3-4节)6-10周(双)/校区:长清湖校区/场地:文渊楼C座458/教师:柏静/学分:3.5"
    )
    _name, _start, _end, detail = _split_courses(text)[0]
    row = TimetableRow(title="计算机组成原理")
    _parse_detail(detail, row)
    assert row.week_parity == "even"
    assert row.week_start == 6 and row.week_end == 10


def test_clean_name_strips_decoration() -> None:
    assert _clean_name("★操作系统★") == "操作系统"
    assert _clean_name(" / Java程序设计 ") == "Java程序设计"


def test_cut_detail_stops_at_credit() -> None:
    body = "1-16周/场地:A101/学分:2.0下一门课"
    detail, consumed = _cut_detail(body)
    assert detail.endswith("学分:2.0")
    assert body[consumed:] == "下一门课"


def test_column_geometry() -> None:
    centers = [133.0, 236.8, 340.7, 444.5, 548.4, 652.2, 756.1]
    bounds = _column_bounds(centers)
    assert len(bounds) == len(centers) + 1
    # 列内任意点应落回同一列
    for index, center in enumerate(centers):
        assert _column_of(center, bounds, len(centers)) == index
        assert _column_of(center - 40, bounds, len(centers)) == index


def test_period_label() -> None:
    row = TimetableRow(title="课", period_start=3, period_end=4)
    assert row.period_label == "第3-4节"
    assert TimetableRow(title="课").period_label == "【待确认】"


def test_free_course_marks_everything_pending() -> None:
    """「其他课程：…」没有星期/节次，必须整行标待确认。"""
    text = (
        "其他课程：形势与政策(3)★崔德华(共4周)/6-9周/"
        "智能本2501;物联本2501"
    )
    row = _parse_free_course(text)
    assert row is not None
    assert row.title == "形势与政策(3)"
    assert row.teacher == "崔德华"
    assert (row.week_start, row.week_end) == (6, 9)
    assert row.weekday is None
    assert "weekday" in row.pending and "period" in row.pending
    assert "start_time" in row.pending and "end_time" in row.pending


# ---------------------------------------------------------------------- #
# 兼容不同教务系统的写法（不能只支持样本 PDF 那一种）
# ---------------------------------------------------------------------- #
def test_weekday_aliases() -> None:
    from app.services.timetable import LABEL_TO_WEEKDAY

    assert LABEL_TO_WEEKDAY["星期一"] == 1
    assert LABEL_TO_WEEKDAY["周一"] == 1
    assert LABEL_TO_WEEKDAY["礼拜三"] == 3
    assert LABEL_TO_WEEKDAY["周天"] == 7
    assert LABEL_TO_WEEKDAY["星期天"] == 7


def test_period_marker_variants() -> None:
    """"(1-2节)" / "(第1-2节)" / "（1~2节）" 都应被识别。"""
    for marker in ("(1-2节)", "(第1-2节)", "（1~2节）"):
        courses = _split_courses(f"课程A★{marker}1-16周/学分:2.0")
        assert courses, marker
        assert courses[0][1] == 1 and courses[0][2] == 2, marker


def test_field_synonyms() -> None:
    """地点/老师 等同义字段名也要能取到。"""
    detail = "1-16周/地点:教三-201/老师:李四/学分:2.0"
    row = TimetableRow(title="课程B")
    _parse_detail(detail, row)
    assert row.location == "教三-201"
    assert row.teacher == "李四"