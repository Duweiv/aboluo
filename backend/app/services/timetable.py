"""课表 PDF 解析（按坐标还原"星期列 + 节次"）。

为什么不能直接 extract_text：
    教务系统导出的课表是"7 列 × 若干节次行"的网格，一门课属于星期几
    完全由**绘制坐标**决定。``page.extract_text()`` 只按内容流顺序输出文字，
    列信息会彻底丢失——这正是"复制进去读不出来"的根本原因。

本模块的做法：
    1. 用 ``visitor_text`` 拿到每个文本片段的 (x, y)；
    2. 用表头「星期一…星期日」的 x 坐标算出 7 个列区间；
    3. 把每列的文字按 y 从上到下拼成一段文本（跨页续排也能接上）；
    4. 用 ``(3-4节)…学分:x.x`` 这种固定结构切出一门门课程。

时间处理：课表里只有"节次"，没有钟点。按项目规则**不猜测**，
未提供 ``period_map``（节次→时间对照）时一律输出 ``start_time=null``
并把 ``start_time/end_time`` 标记为待确认。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from io import BytesIO

from pypdf import PdfReader

from ..utils.weeks import parse_weeks

WEEKDAY_LABELS: dict[int, str] = {
    1: "星期一",
    2: "星期二",
    3: "星期三",
    4: "星期四",
    5: "星期五",
    6: "星期六",
    7: "星期日",
}

# 不同教务系统对星期的写法不一，统一收敛成 1..7
LABEL_TO_WEEKDAY: dict[str, int] = {}
for _day, _label in WEEKDAY_LABELS.items():
    for _alias in (_label, _label.replace("星期", "周"), _label.replace("星期", "礼拜")):
        LABEL_TO_WEEKDAY[_alias] = _day
LABEL_TO_WEEKDAY["周天"] = 7
LABEL_TO_WEEKDAY["星期天"] = 7
LABEL_TO_WEEKDAY["星期日"] = 7

# 表格左侧的固定标签，不参与正文
LEFT_LABELS = {"时间段", "节次", "上午", "下午", "晚上", "中午"}

# 教务系统对"还没排教室"的占位写法，按缺省处理
UNPLACED_LOCATIONS = {"未排地点", "未安排", "待定"}

# "(3-4节)" —— 一门课详情的起点；兼容"第3-4节"、全角括号、波浪线分隔
_PERIOD_MARKER = re.compile(r"[(（]\s*第?\s*(\d{1,2})\s*[-~－—]\s*(\d{1,2})\s*节?\s*[)）]")
# 详情以 "学分:2.0" 收尾，其后紧跟下一门课的名字
_CREDIT_END = re.compile(r"学分\s*[:：]\s*\d+(?:\.\d+)?")
# 周次文本
_WEEKS = re.compile(r"(\d+(?:\s*[-,]\s*\d+)*)\s*周\s*(?:[\(（]\s*([单双])\s*[\)）])?")
# 字段名各校写法不同，用同义词组覆盖（分隔符全角/半角都接受）
_FIELD_RE = {
    "campus": re.compile(r"校区\s*[:：]\s*([^/]*)"),
    "location": re.compile(r"(?:场地|地点|教室|上课地点)\s*[:：]\s*([^/]*)"),
    "teacher": re.compile(r"(?:教师|老师|任课教师|授课教师)\s*[:：]\s*([^/]*)"),
    "teaching_class": re.compile(r"教学班\s*[:：]\s*([^/]*)"),
    "class_members": re.compile(r"教学班组成\s*[:：]\s*([^/]*)"),
    "assessment": re.compile(r"考核方式\s*[:：]\s*([^/]*)"),
}

# 课程名里常见的装饰符
_NAME_NOISE = re.compile(r"[★☆◆■□●○▲△※\s]+")


@dataclass
class TimetableRow:
    """解析出的一门课（字段与"字段清单"一一对应）。"""

    title: str
    weekday: int | None = None
    period_start: int | None = None
    period_end: int | None = None
    weeks_text: str = ""
    week_start: int | None = None
    week_end: int | None = None
    week_parity: str = "all"
    location: str | None = None
    campus: str | None = None
    teacher: str | None = None
    teaching_class: str | None = None
    start_time: str | None = None
    end_time: str | None = None
    pending: list[str] = field(default_factory=list)

    @property
    def weekday_label(self) -> str:
        return WEEKDAY_LABELS.get(self.weekday or 0, "【待确认】")

    @property
    def period_label(self) -> str:
        if self.period_start is None or self.period_end is None:
            return "【待确认】"
        if self.period_start == self.period_end:
            return f"第{self.period_start}节"
        return f"第{self.period_start}-{self.period_end}节"

    def dedupe_key(self) -> tuple:
        return (
            self.title,
            self.weekday,
            self.period_start,
            self.period_end,
            self.weeks_text,
            self.teacher,
            self.location,
        )


@dataclass
class TimetableParse:
    rows: list[TimetableRow] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    page_count: int = 0
    fragment_count: int = 0


def _clean_name(raw: str) -> str:
    """清掉课程名两端的噪声：装饰符、上一门课的残留分隔符。"""
    text = raw.strip().strip("/").strip()
    text = _NAME_NOISE.sub("", text)
    return text.strip()


def _cut_detail(body: str) -> tuple[str, int]:
    """从一门课详情的正文里切出"到学分结束"的部分，返回 (详情, 消费字符数)。"""
    match = _CREDIT_END.search(body)
    if match is None:
        return body, len(body)
    return body[: match.end()], match.end()


def _parse_detail(detail: str, row: TimetableRow) -> None:
    """把 '/校区:…/场地:…/教师:…' 这类平铺字段填进 row。"""
    for name, pattern in _FIELD_RE.items():
        match = pattern.search(detail)
        if match:
            value = match.group(1).strip()
            if value:
                setattr(row, name, value)

    match = _WEEKS.search(detail)
    if match:
        spec = parse_weeks(match.group(0))
        row.weeks_text = spec.text
        row.week_start = spec.start
        row.week_end = spec.end
        row.week_parity = spec.parity


def _split_courses(column_text: str) -> list[tuple[str, int, int, str]]:
    """把一列的文字切成 [(课程名, 起始节, 结束节, 详情), …]。

    依赖教务系统的固定结构：``课程名 (x-y节)周次/校区:…/学分:x.x``，
    一门课详情以 ``学分:x.x`` 收尾，紧接着是下一门课的名字。
    """
    markers = list(_PERIOD_MARKER.finditer(column_text))
    if not markers:
        return []

    results: list[tuple[str, int, int, str]] = []
    cursor = 0
    for index, marker in enumerate(markers):
        name = _clean_name(column_text[cursor:marker.start()])
        body_end = markers[index + 1].start() if index + 1 < len(markers) else len(column_text)
        detail, consumed = _cut_detail(column_text[marker.end():body_end])
        cursor = marker.end() + consumed
        if name:
            results.append((name, int(marker.group(1)), int(marker.group(2)), detail))
    return results


def _parse_free_course(text: str) -> TimetableRow | None:
    """解析"其他课程：形势与政策(3)★崔德华(共4周)/6-9周/…"这类无星期信息的内容。

    这类条目标不出星期与节次，按规则全部标为待确认，等人工补充。
    """
    body = text
    for prefix in ("其他课程：", "其他课程:"):
        if prefix in body:
            body = body.split(prefix, 1)[1]
            break
    title = re.split(r"[★☆]", body, 1)[0].strip()
    if not title:
        return None

    row = TimetableRow(title=title)
    teacher = re.search(r"[★☆]\s*([^/(（]+)", body)
    if teacher:
        row.teacher = teacher.group(1).strip()

    # 优先匹配区间写法（"6-9周"），避免被"共4周"里的"4周"抢先命中
    weeks = re.search(r"(\d+\s*-\s*\d+)\s*周", body) or re.search(r"(\d+)\s*周", body)
    if weeks:
        spec = parse_weeks(weeks.group(1) + "周")
        row.weeks_text = spec.text
        row.week_start = spec.start
        row.week_end = spec.end
        row.week_parity = spec.parity

    row.pending.extend(["weekday", "period", "start_time", "end_time"])
    if row.week_start is None:
        row.pending.append("weeks")
    if not row.location:
        row.pending.append("location")
    if not row.teacher:
        row.pending.append("teacher")
    return row


def _read_fragments(page) -> list[tuple[float, float, str]]:
    """取出页面上的文本片段 (y, x, text)。"""
    fragments: list[tuple[float, float, str]] = []

    def visitor(text, _cm, tm, _font, _size):
        stripped = (text or "").strip()
        if stripped:
            fragments.append((float(tm[5]), float(tm[4]), stripped))

    page.extract_text(visitor_text=visitor)
    return fragments


def _column_bounds(centers: list[float]) -> list[float]:
    """由表头中心点推出 8 条分界线的坐标。"""
    if len(centers) < 2:
        return []
    spacing = (centers[-1] - centers[0]) / (len(centers) - 1)
    half = spacing / 2
    return [centers[0] - half] + [center + half for center in centers]


def _column_of(x: float, bounds: list[float], count: int) -> int:
    """返回 0..count-1 的列下标。"""
    for index in range(count):
        if bounds[index] <= x < bounds[index + 1]:
            return index
    return count - 1 if x >= bounds[-1] else 0


def _resolve_period_map(period_map: dict) -> dict[int, tuple[str, str]]:
    """把"节次 → (开始, 结束)"展开成按单个节次索引的表。

    键可以是单个节次（``"3"``），也可以是区段（``"3-4"``，对应课表里的"第3-4节"）。
    区段只声明首尾时刻：把区段的开始用于该区段第一节课、结束用于最后一节，
    中间节次同样落到这个区间——**不臆造每节课的具体时刻**。
    """
    resolved: dict[int, tuple[str, str]] = {}
    for key, value in period_map.items():
        start, end = str(value[0]), str(value[1])
        parts = str(key).replace(" ", "").split("-")
        try:
            if len(parts) == 1:
                resolved[int(parts[0])] = (start, end)
            else:
                low, high = int(parts[0]), int(parts[1])
                for period in range(low, high + 1):
                    resolved.setdefault(period, (start, end))
        except (TypeError, ValueError):
            continue
    return resolved


def parse_timetable_pdf(
    data: bytes,
    period_map: dict | None = None,
) -> TimetableParse:
    """解析教务系统导出的课表 PDF。

    :param data: PDF 字节
    :param period_map: 可选的"节次 → (开始, 结束)"对照表，形如 ``{"3-4": ("10:00","11:40")}``；
                       不提供时时间为 ``None`` 并标记待确认（规则②③：不猜时间）。
    """
    resolved_periods = _resolve_period_map(period_map or {})
    reader = PdfReader(BytesIO(data))
    parse = TimetableParse(page_count=len(reader.pages))

    pages: list[tuple[list[tuple[float, float, str]], float | None]] = []
    centers: list[float] = []
    for page in reader.pages:
        fragments = _read_fragments(page)
        parse.fragment_count += len(fragments)
        header_y: float | None = None
        headers = [(x, text) for y, x, text in fragments if text in LABEL_TO_WEEKDAY]
        if len(headers) >= 2 and not centers:
            headers.sort(key=lambda item: item[0])
            centers = [x for x, _ in headers]
            header_y = max(y for y, x, text in fragments if text in LABEL_TO_WEEKDAY)
        pages.append((fragments, header_y))

    if not centers:
        parse.warnings.append("未找到「星期一…星期日」表头，无法确定星期列，请检查 PDF 版式")
        return parse

    bounds = _column_bounds(centers)
    column_count = len(centers)

    # 每一列的文字按页序 + y 从上到下拼接（跨页续排的课程也能接上）
    column_texts: list[list[str]] = [[] for _ in range(column_count)]
    left_parts: list[str] = []
    for fragments, header_y in pages:
        for y, x, text in sorted(fragments, key=lambda item: (-item[0], item[1])):
            if text in LABEL_TO_WEEKDAY or text in LEFT_LABELS:
                continue
            if header_y is not None and y > header_y - 1:
                continue  # 标题行（学年、学号、姓名）
            if x < bounds[0]:
                # 左侧说明区（"其他课程：…"）没有星期信息，单独收集后解析
                if len(text) > 3 and not text.isdigit():
                    left_parts.append(text)
                continue
            column_texts[_column_of(x, bounds, column_count)].append(text)

    if left_parts:
        parse.notes.append("".join(left_parts))
        left_parts.clear()

    seen: set[tuple] = set()
    for index, parts in enumerate(column_texts):
        weekday = index + 1
        joined = "".join(parts)
        for name, period_start, period_end, detail in _split_courses(joined):
            row = TimetableRow(
                title=name,
                weekday=weekday,
                period_start=period_start,
                period_end=period_end,
            )
            _parse_detail(detail, row)

            if resolved_periods:
                start = resolved_periods.get(row.period_start or -1)
                end = resolved_periods.get(row.period_end or -1)
                if start and end:
                    row.start_time = start[0]
                    row.end_time = end[1]

            # 缺什么就标什么，绝不脑补
            if row.period_start is None or row.period_end is None:
                row.pending.append("period")
            if row.week_start is None:
                row.pending.append("weeks")
            if row.start_time is None:
                row.pending.append("start_time")
            if row.end_time is None:
                row.pending.append("end_time")
            if not row.location or row.location in UNPLACED_LOCATIONS:
                row.pending.append("location")
            if not row.teacher:
                row.pending.append("teacher")

            if row.dedupe_key() in seen:
                continue
            seen.add(row.dedupe_key())
            parse.rows.append(row)

    # "其他课程：xxx" 这类说明区内容没有星期/节次，单独成行并全部标待确认
    for note in parse.notes:
        row = _parse_free_course(note)
        if row is not None and row.dedupe_key() not in seen:
            seen.add(row.dedupe_key())
            parse.rows.append(row)

    if not resolved_periods:
        parse.warnings.append(
            "课表只标注了节次、没有钟点时间：开始/结束时间已标记为待确认。"
            "请在「学期设置」里填写节次时间对照（或调用时传 period_map），再重新解析。"
        )
    if parse.notes:
        parse.warnings.append("「其他课程」等说明区内容缺少星期/节次，已单独列出并标为待确认")

    parse.rows.sort(key=lambda row: (row.weekday or 9, row.period_start or 99, row.title))
    return parse