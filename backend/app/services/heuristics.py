"""本地规则提取器（无大模型时的降级方案，也用于单元测试基线）。

它只做"文本模式 → 结构化日程"的启发式解析，覆盖中文通知里最常见的写法：

    高等数学 周一 3-4节 教学楼A301
    操作系统作业3  截止 11月20日 23:59
    明天下午 14:00-16:00 在图书馆报告厅 参加开题答辩
    2025年11月18日 08:00 计算机组成原理 实验楼B204

能力边界（刻意保守，避免"编造"日程）：
* 不解析复杂自然语言（如"下个月第三个周五"），交由大模型处理；
* "每周一"这类重复课程只生成最近的一次，并在 warnings 中提示；
* 无法确定时间锚点的段落会被跳过并提示，而不是硬造一条日程。
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import date, datetime, time, timedelta

from ..schemas import ScheduleDraft, ScheduleType, coerce_schedule_type
from ..utils.timeparse import parse_hhmm

# ---------------------------------------------------------------------- #
# 基础常量
# ---------------------------------------------------------------------- #
WEEKDAY_CN = {"一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6}

# 国内高校常见节次时间表（可自行调整），索引 0 对应第 1 节
PERIOD_TIMES: list[tuple[time, time]] = [
    (time(8, 0), time(8, 45)),
    (time(8, 55), time(9, 40)),
    (time(10, 0), time(10, 45)),
    (time(10, 55), time(11, 40)),
    (time(14, 0), time(14, 45)),
    (time(14, 55), time(15, 40)),
    (time(16, 0), time(16, 45)),
    (time(16, 55), time(17, 40)),
    (time(19, 0), time(19, 45)),
    (time(19, 55), time(20, 40)),
    (time(20, 50), time(21, 35)),
    (time(21, 45), time(22, 30)),
]

# 各类型的默认时长与默认提醒
DEFAULT_DURATION_MINUTES = {
    ScheduleType.COURSE: 95,
    ScheduleType.HOMEWORK: 60,
    ScheduleType.EXAM: 120,
    ScheduleType.ACTIVITY: 90,
    ScheduleType.TASK: 60,
    ScheduleType.OTHER: 60,
}
DEFAULT_REMIND_MINUTES = {
    ScheduleType.COURSE: 15,
    ScheduleType.HOMEWORK: 1440,
    ScheduleType.EXAM: 1440,
    ScheduleType.ACTIVITY: 30,
    ScheduleType.TASK: 30,
    ScheduleType.OTHER: 15,
}

# ---------------------------------------------------------------------- #
# 正则
# ---------------------------------------------------------------------- #
_RE_YMD = re.compile(r"(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*[日号]?")
_RE_MD = re.compile(r"(?<![\d\-/.])(\d{1,2})\s*[月/]\s*(\d{1,2})\s*[日号]?(?![\d:：])")
_RE_MD_DASH = re.compile(r"(?<![\d/])(\d{1,2})[-.](\d{1,2})(?![\d:：节周])(?!\s*[点时])")
_RE_RELATIVE = re.compile(r"(大后天|后天|明天|明日|明晚|今晚|今天|今日)")
_RE_WEEKDAY = re.compile(r"(本|这|下|上)?\s*(?:周|星期|礼拜)\s*([一二三四五六日天])")

_RE_RANGE_HHMM = re.compile(
    r"(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~—–至到]\s*(\d{1,2})\s*[:：]\s*(\d{2})"
)
_RE_RANGE_HOUR = re.compile(
    r"(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[点时]\s*(半|\d{1,2})?\s*分?\s*[-~—–至到]\s*"
    r"(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[点时]\s*(半|\d{1,2})?\s*分?"
)
_RE_SINGLE_HHMM = re.compile(
    r"(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[:：]\s*(\d{2})"
)
_RE_SINGLE_HOUR = re.compile(
    r"(上午|下午|晚上|中午|早上|凌晨)\s*(\d{1,2})\s*[点时](半|\d{1,2})?\s*分?"
)
_RE_PERIOD_RANGE = re.compile(r"第?\s*(\d{1,2})\s*[-~—–至到]\s*(\d{1,2})\s*节")
_RE_PERIOD_SINGLE = re.compile(r"第\s*(\d{1,2})\s*节")

_RE_LOCATION_LABEL = re.compile(
    r"(?:地点|教室|上课地点|会议地点|场地|地点为)\s*[:：]?\s*([^\s，,。;；、]{2,40})"
)
_RE_LOCATION_HINT = re.compile(
    r"([\u4e00-\u9fa5]{0,6}(?:图书馆报告厅|教学楼|实验楼|综合楼|图书馆|体育馆|报告厅|会议室|实验室|机房|教室|礼堂|操场|"
    r"活动中心|中心|广场|体育场|运动场|球场|食堂|宿舍|馆|楼)"
    r"\s*[A-Za-z]?\s*-?\s*\d{0,4}\s*[室号]?)"
)
_RE_ROOM_CODE = re.compile(r"(?<![A-Za-z0-9])([A-Z]\s?\d{3,4}[A-Za-z]?)(?![A-Za-z0-9])")

_RE_DEADLINE = re.compile(r"截止|截至|deadline|ddl|最晚|之前提交|前提交|提交时间", re.IGNORECASE)
_RE_WEEKLY = re.compile(r"每\s*(?:周|星期|礼拜)\s*[一二三四五六日天]")

# 类型判定关键词，顺序即优先级
_TYPE_KEYWORDS: list[tuple[ScheduleType, re.Pattern[str]]] = [
    (ScheduleType.EXAM, re.compile(r"考试|测验|期中|期末|补考|小测|quiz|exam", re.IGNORECASE)),
    (ScheduleType.HOMEWORK, re.compile(r"作业|实验报告|预习报告|报告(?!厅)|论文|预习|练习|提交|deadline|ddl|截止", re.IGNORECASE)),
    (ScheduleType.ACTIVITY, re.compile(
        r"会议|例会|班会|活动|社团|面试|答辩|比赛|竞赛|讲座|宣讲|培训|开题|组会|"
        r"运动会|晚会|演出|展览|展演|沙龙|论坛|典礼|开幕式|闭幕式|招新|迎新|团建|聚会|"
        r"志愿|参观|社会实践|观影|音乐会|读书会|分享会|升旗"
    )),
    (ScheduleType.COURSE, re.compile(r"课程|上课|课|节|实验课|习题课")),
]

# 通知类文本里的装饰字符：emoji、"🕑"这类图标，以及从微信/QQ 复制时混进来的乱码字母
_RE_DECORATION = re.compile(
    "["
    "\U0001F000-\U0001FAFF"  # emoji
    "\u2600-\u27BF"          # 杂项符号 / dingbat（📚🕑📍👥 等）
    "\u2B00-\u2BFF"
    "\uFE0F\u200D"
    "\u2190-\u21FF"
    "\u0100-\u02FF"          # 拉丁扩展：ĦőľŀţŞ 这类复制产生的乱码
    "\u1E00-\u1EFF"
    "]"
)
# 日期后面常跟的"（周六）"，删掉日期后要一起清掉
_RE_WEEKDAY_BRACKET = re.compile(r"[（(]\s*(?:周|星期|礼拜)[一二三四五六日天]\s*[）)]")
# 通知类标题的常见结尾
_RE_HEADLINE_TAIL = re.compile(r"(?:通知|公告|邀请函|海报|方案|安排|预告)\s*$")
# 小节标题："一、活动基本信息"、"【学院承办四项关卡】"
_RE_SECTION_HEAD = re.compile(r"^(?:[一二三四五六七八九十]+、|【[^】]{2,20}】\s*$)")
# 标题前缀噪声：编号、"课程："、"通知：" 等
_RE_LEADING_INDEX = re.compile(r"^\s*(?:[（(]?\d{1,2}[)）.、]|[①②③④⑤⑥⑦⑧⑨⑩]|[-*•·])\s*")
# 长标签必须排在短标签前面，否则"活动名称："会被"活动："截胡
_RE_LEADING_LABEL = re.compile(
    r"^\s*(?:活动名称|活动主题|活动时间|活动地点|会议主题|课程名称|课程|科目|事件名称|事件|事项名称|事项|"
    r"名称|主题|日期|作业|任务|活动|考试|通知|提醒|内容)\s*[:：]\s*"
)
# 方括号包起来的"类型标签"不是活动名：剔除 【活动】、（会议）、[讲座] 等
_RE_LABEL_BRACKET = re.compile(
    r"[【\[（(]\s*(?:活动|会议|讲座|通知|提醒|事项|课程|作业|考试|班会|组会|比赛)\s*[】\]）)]"
)
# 整个标题被括号/引号包住： 【迎新晚会】 → 迎新晚会
_RE_WRAP_BRACKET = re.compile(r"^[【\[（(“\"「『]\s*(.+?)\s*[】\]）)”\"」』]$")
# 纯属性行（时间/地点/主办…），这类行不可能是活动名
_RE_ATTR_LINE = re.compile(
    r"^\s*(?:时间|日期|活动时间|地点|活动地点|场地|教室|地址|备注|主办|承办|协办|参加人员|参会人员|面向对象|报名方式)\s*[:：]"
)
# 明确的"名字"标注行
_RE_NAME_LINE = re.compile(r"^\s*(?:活动名称|活动主题|事件名称|事项名称|课程名称|名称|主题)\s*[:：]")
# 标题开头单独的类型词（无冒号，靠空格分隔）："活动 社团招新" → "社团招新"
_RE_LEADING_BARE_LABEL = re.compile(r"^\s*(?:活动|会议|讲座|通知|提醒)\s+(?=\S)")
_RE_SEPARATORS = re.compile(r"[|｜,，;；]+")


@dataclass
class ParsedTime:
    """一行文本中解析出的时间信息。"""

    day: date | None = None
    start: datetime | None = None
    end: datetime | None = None
    spans: list[tuple[int, int]] = field(default_factory=list)
    is_deadline: bool = False
    has_anchor: bool = False

    @property
    def has_date(self) -> bool:
        return self.day is not None


def _safe_date(year: int, month: int, day: int) -> date | None:
    try:
        return date(year, month, day)
    except ValueError:
        return None


def _coerce_hour(kw: str | None, hour: int) -> int:
    """把"下午3点"这类表述中的 3 转成 15。"""
    if kw in ("下午", "晚上") and hour < 12:
        return hour + 12
    if kw == "中午" and hour < 11:
        return hour + 12
    if kw in ("上午", "早上", "凌晨") and hour == 12:
        return 0
    return hour


def _minute_from_token(token: str | None) -> int:
    if not token:
        return 0
    if token == "半":
        return 30
    try:
        return int(token)
    except ValueError:
        return 0


def _find_date(text: str, base: date) -> tuple[date | None, list[tuple[int, int]]]:
    """在文本中查找日期，返回 (日期, 需要从标题中剔除的区间)。"""
    spans: list[tuple[int, int]] = []

    match = _RE_YMD.search(text)
    if match:
        parsed = _safe_date(int(match.group(1)), int(match.group(2)), int(match.group(3)))
        if parsed:
            return parsed, [match.span()]

    # 相对日期：今天/明天/后天
    match = _RE_RELATIVE.search(text)
    if match:
        offsets = {"今天": 0, "今日": 0, "今晚": 0, "明天": 1, "明日": 1, "明晚": 1, "后天": 2, "大后天": 3}
        return base + timedelta(days=offsets[match.group(1)]), [match.span()]

    # 周几：本周/下周/上周，或裸"周一"（取未来最近一次）
    match = _RE_WEEKDAY.search(text)
    if match:
        qualifier, weekday_char = match.group(1), match.group(2)
        target = WEEKDAY_CN[weekday_char]
        monday = base - timedelta(days=base.weekday())
        if qualifier == "下":
            monday += timedelta(days=7)
        elif qualifier == "上":
            monday -= timedelta(days=7)
        candidate = monday + timedelta(days=target)
        if qualifier is None and candidate < base:
            # "周一"出现在周日之后，通常指下一周
            candidate += timedelta(days=7)
        return candidate, [match.span()]

    match = _RE_MD.search(text)
    if match:
        parsed = _safe_date(base.year, int(match.group(1)), int(match.group(2)))
        if parsed:
            # "10月20日19:00"：正则为了避开数字会漏掉"日"，这里补回区间末尾，
            # 否则标题里会留一个孤零零的"日"
            end = match.end()
            if end < len(text) and text[end] in "日号":
                end += 1
            # 跨年：如果日期比基准早很多（> 180 天），认为指下一年
            if parsed < base - timedelta(days=180):
                parsed = _safe_date(base.year + 1, int(match.group(1)), int(match.group(2))) or parsed
            return parsed, [(match.start(), end)]

    match = _RE_MD_DASH.search(text)
    if match:
        parsed = _safe_date(base.year, int(match.group(1)), int(match.group(2)))
        if parsed:
            return parsed, [match.span()]

    return None, spans


def _find_time_range(text: str, day: date | None, base: date) -> ParsedTime | None:
    """解析时间区间或单个时刻；找不到返回 None。"""
    target_day = day or base
    result = ParsedTime(day=day, has_anchor=True)

    match = _RE_RANGE_HHMM.search(text)
    if match:
        start_hm = (int(match.group(1)), int(match.group(2)))
        end_hm = (int(match.group(3)), int(match.group(4)))
        if start_hm[0] <= 23 and end_hm[0] <= 23:
            result.start = datetime.combine(target_day, time(*start_hm))
            result.end = datetime.combine(target_day, time(*end_hm))
            result.spans.append(match.span())
            return _finalize_range(result)

    match = _RE_RANGE_HOUR.search(text)
    if match:
        start_hour = _coerce_hour(match.group(1), int(match.group(2)))
        start_minute = _minute_from_token(match.group(3))
        end_hour = _coerce_hour(match.group(4), int(match.group(5)))
        end_minute = _minute_from_token(match.group(6))
        if start_hour <= 23 and end_hour <= 23:
            result.start = datetime.combine(target_day, time(start_hour, start_minute))
            result.end = datetime.combine(target_day, time(end_hour, end_minute))
            result.spans.append(match.span())
            return _finalize_range(result)

    # 节次区间优先于单个时刻（"3-4节"信息量更足）
    match = _RE_PERIOD_RANGE.search(text)
    if match:
        first, last = int(match.group(1)), int(match.group(2))
        start_end = _period_bounds(first, last)
        if start_end:
            result.start = datetime.combine(target_day, start_end[0])
            result.end = datetime.combine(target_day, start_end[1])
            result.spans.append(match.span())
            return result

    match = _RE_PERIOD_SINGLE.search(text)
    if match:
        period = int(match.group(1))
        start_end = _period_bounds(period, period)
        if start_end:
            result.start = datetime.combine(target_day, start_end[0])
            result.end = datetime.combine(target_day, start_end[1])
            result.spans.append(match.span())
            return result

    match = _RE_SINGLE_HHMM.search(text)
    if match:
        hour = _coerce_hour(match.group(1), int(match.group(2)))
        minute = int(match.group(3))
        if hour <= 23 and minute <= 59:
            result.start = datetime.combine(target_day, time(hour, minute))
            result.spans.append(match.span())
            return result

    match = _RE_SINGLE_HOUR.search(text)
    if match:
        hour = _coerce_hour(match.group(1), int(match.group(2)))
        minute = _minute_from_token(match.group(3))
        if hour <= 23:
            result.start = datetime.combine(target_day, time(hour, minute))
            result.spans.append(match.span())
            return result

    if day is not None:
        # 只有日期没有时刻：交给调用方按类型补默认时间
        result.has_anchor = True
        return result
    return None


def _finalize_range(parsed: ParsedTime) -> ParsedTime:
    """跨零点（22:00-01:00）时把结束时间顺延到次日。"""
    if parsed.start and parsed.end and parsed.end <= parsed.start:
        parsed.end += timedelta(days=1)
    return parsed


def _period_bounds(first: int, last: int) -> tuple[time, time] | None:
    """把"第几节"映射成具体时刻。"""
    if not (1 <= first <= len(PERIOD_TIMES) and 1 <= last <= len(PERIOD_TIMES)) or first > last:
        return None
    return PERIOD_TIMES[first - 1][0], PERIOD_TIMES[last - 1][1]


def _find_location(text: str) -> tuple[str | None, list[tuple[int, int]]]:
    """查找地点：显式"地点：xxx" > 楼馆室提示词 > 房间号编码。"""
    match = _RE_LOCATION_LABEL.search(text)
    if match:
        return match.group(1).strip("，。;；"), [match.span()]

    match = _RE_LOCATION_HINT.search(text)
    if match:
        # 去掉"在/于/到"等介词，避免地点里混入动词
        candidate = re.sub(r"^[在于去到]\s*", "", match.group(1).strip())
        # 过滤把"教学楼"当标题词的误判：至少要带数字，或本身是明确的场地后缀
        if re.search(r"\d", candidate) or re.search(r"馆|厅|场|楼|室|中心|广场|食堂|宿舍|基地|公园", candidate):
            return candidate, [match.span()]

    match = _RE_ROOM_CODE.search(text)
    if match:
        return match.group(1).replace(" ", ""), [match.span()]

    return None, []


def detect_type(text: str) -> ScheduleType:
    """按关键词猜测日程类型。"""
    for schedule_type, pattern in _TYPE_KEYWORDS:
        if pattern.search(text):
            return schedule_type
    return ScheduleType.TASK


def _clean_title(text: str, spans: list[tuple[int, int]]) -> str:
    """剔除已识别的时间/地点片段，清掉编号与标签，得到标题。"""
    if spans:
        # 从后往前删，避免下标位移
        for start, end in sorted(spans, key=lambda item: item[0], reverse=True):
            text = text[:start] + " " + text[end:]
    title = _RE_LEADING_INDEX.sub("", text.strip())
    title = _RE_LABEL_BRACKET.sub(" ", title)
    title = _RE_LEADING_LABEL.sub("", title)
    title = _RE_LEADING_BARE_LABEL.sub("", title)
    title = _RE_SEPARATORS.sub(" ", title)
    # 剔除被时间/地点占位后残留的孤立介词与连接词
    title = re.sub(r"(?<!\S)(?:在|于|到|的)(?!\S)", " ", title)
    title = re.sub(r"\s{2,}", " ", title).strip(" -—–·:：")
    # "10月20日19:00" 这类写法在删掉日期后可能残留一个"日/号"
    title = re.sub(r"^[日月号]\s*", "", title)
    # 删掉日期后残留的"（周六）"
    title = _RE_WEEKDAY_BRACKET.sub(" ", title)
    # 只剩"兹定于""将于"这类引导词时清掉
    title = re.sub(r"^(?:兹定于|定于|将于|谨定于|拟定于|拟于|计划于)\s*", "", title)
    # 整体被括号/引号包住的名字去掉外壳（【迎新晚会】→ 迎新晚会）
    wrapped = _RE_WRAP_BRACKET.match(title)
    if wrapped and wrapped.group(1).strip():
        title = wrapped.group(1).strip()
    # 标题结尾的"通知/公告"是文种不是名字，去掉（"12·5主题活动通知" → "12·5主题活动"）
    for suffix in ("通知", "公告"):
        if title.endswith(suffix) and len(title) - len(suffix) >= 4:
            title = title[: -len(suffix)]
    title = re.sub(r"\s{2,}", " ", title)
    return title.strip(" -—–·:：")


def _has_time_word(text: str) -> bool:
    """判断一行是否包含时间锚点（用于决定按行拆分还是整段合并）。"""
    return bool(
        _RE_YMD.search(text)
        or _RE_MD.search(text)
        or _RE_MD_DASH.search(text)
        or _RE_RELATIVE.search(text)
        or _RE_WEEKDAY.search(text)
        or _RE_RANGE_HHMM.search(text)
        or _RE_RANGE_HOUR.search(text)
        or _RE_SINGLE_HHMM.search(text)
        or _RE_SINGLE_HOUR.search(text)
        or _RE_PERIOD_RANGE.search(text)
        or _RE_PERIOD_SINGLE.search(text)
    )


def _clean_line_title(line: str, base: date) -> str:
    """只针对单行计算时间/地点区间再清标题（用于标题来源不是主行的情况）。"""
    day, date_spans = _find_date(line, base)
    parsed = _find_time_range(line, day, base)
    spans = list(date_spans)
    if parsed is not None:
        spans += parsed.spans
    _, location_spans = _find_location(line)
    spans += location_spans
    return _clean_title(line, spans)


def _pick_title_source(main_line: str, extra_lines: list[str]) -> str:
    """挑一行当标题来源。

    多行通知最常见的长这样：主行只有"时间：10月20日 19:00"，名字在另一行
    "名称：迎新晚会"。直接用主行会把标题取成"时间"，所以这里先找显式的名字行，
    再找像标题的整句（以"通知/公告"结尾），最后看主行是不是纯属性行。
    """
    for line in extra_lines:
        if _RE_NAME_LINE.match(line):
            return line
    # 段内自带标题行："12·5国际志愿者日主题活动通知"
    for line in [main_line] + extra_lines:
        if _RE_HEADLINE_TAIL.search(line) and len(line.strip()) >= 6 and not _has_time_word(line):
            return line
    if _RE_ATTR_LINE.match(main_line):
        for line in extra_lines:
            if not _RE_ATTR_LINE.match(line) and not _RE_NAME_LINE.match(line):
                if len(line.strip()) > 1 and not _has_time_word(line):
                    return line
    return main_line


def _build_event(
    main_line: str,
    extra_lines: list[str],
    base: date,
    *,
    title_hint: str | None = None,
) -> tuple[ScheduleDraft | None, list[str]]:
    """把一行主文本 + 若干补充行组装成一条草稿。"""
    warnings: list[str] = []
    combined = " ".join([main_line] + extra_lines)

    day, date_spans = _find_date(main_line, base)
    parsed = _find_time_range(main_line, day, base)
    if parsed is None and extra_lines:
        # 时间写在下一行的情况："作业3\n截止 11月20日 23:59"
        day, date_spans = _find_date(combined, base)
        parsed = _find_time_range(combined, day, base)

    if parsed is None:
        return None, warnings

    schedule_type = detect_type(combined)
    is_deadline = bool(_RE_DEADLINE.search(combined))
    spans = list(parsed.spans) + date_spans

    location, location_spans = _find_location(combined)
    spans += location_spans

    # ---------- 标题 ----------
    title_source = title_hint or _pick_title_source(main_line, extra_lines)
    if title_source == main_line:
        title = _clean_title(title_source, spans)
    else:
        # 名字在别的行：spans 是针对整段算的，换行后必须重新算区间
        title = _clean_line_title(title_source, base)
    if not title:
        title = _clean_title(combined, spans)
    if not title:
        title = f"{schedule_type.value}（待补充标题）"
        warnings.append("有一处日程未能识别出标题，已使用类型占位，请手动修改")

    # ---------- 时间 ----------
    start = parsed.start or parsed.end
    end = parsed.end

    if start is None and end is None:
        # 只有日期：按类型给默认时间段
        target_day = parsed.day or base
        start = datetime.combine(target_day, time(9, 0))
        end = start + timedelta(minutes=DEFAULT_DURATION_MINUTES[schedule_type])
        warnings.append(f"「{title}」只识别到日期，时间按 09:00 填充，请核对")
    elif start is None:
        start = end - timedelta(minutes=DEFAULT_DURATION_MINUTES[schedule_type])
    elif end is None:
        end = start + timedelta(minutes=DEFAULT_DURATION_MINUTES[schedule_type])

    if is_deadline:
        # 截止类事务：把"截止时刻"作为结束时间，向前取 30 分钟作为提醒窗口
        deadline = end if parsed.end else start
        end = deadline
        start = deadline - timedelta(minutes=30)
        title = f"截止：{title}" if not title.startswith("截止") else title

    if end <= start:
        end = start + timedelta(minutes=DEFAULT_DURATION_MINUTES[schedule_type])

    notes_parts: list[str] = []
    if extra_lines:
        # 已经当标题用的那一行不再重复塞进备注；
        # 小节标题（"一、活动基本信息"）和属性行（"地点：…"）也不是备注
        notes_parts.extend(
            line
            for line in extra_lines
            if line is not title_source
            and not _RE_SECTION_HEAD.match(line.strip())
            and not _RE_ATTR_LINE.match(line.strip())
        )
    if is_deadline and parsed.end:
        notes_parts.append(f"截止时间：{parsed.end:%Y-%m-%d %H:%M}")
    notes = "；".join(part.strip() for part in notes_parts if part and part.strip())[:500] or None

    if _RE_WEEKLY.search(combined):
        warnings.append(f"「{title}」是每周重复的课程，本次只生成了最近一次，可在日历中复制")

    draft = ScheduleDraft(
        title=title[:200],
        type=schedule_type.value,
        start_time=start.isoformat(sep=" ", timespec="minutes"),
        end_time=end.isoformat(sep=" ", timespec="minutes"),
        location=location,
        notes=notes,
        remind_enabled=True,
        remind_minutes=DEFAULT_REMIND_MINUTES[schedule_type],
        source_snippet=combined[:500],
    )
    return draft, warnings


def extract_with_rules(
    text: str,
    *,
    base_date: date | None = None,
    max_items: int = 100,
) -> tuple[list[ScheduleDraft], list[str]]:
    """规则提取入口：返回 (草稿列表, 提示信息)。"""
    base = base_date or date.today()
    warnings: list[str] = []
    drafts: list[ScheduleDraft] = []

    # 0) 先把 emoji 和复制时混进来的乱码字母清掉：
    #    "🕑活动时间：…" 去掉图标后才是可识别的"活动时间：…"
    text = _RE_DECORATION.sub("", text).replace("\ufe0f", "")
    # 文档第一行往往就是标题，留给"块内找不到名字"的情况兜底
    doc_headline = next((line.strip() for line in text.split("\n") if line.strip()), "")

    # 1) 按空行切分逻辑段落；单行文本也能正常处理
    blocks = [block for block in re.split(r"\n\s*\n", text) if block.strip()]
    if not blocks:
        return [], ["未能识别到任何有效文本"]
    skipped_no_time: list[str] = []

    for block in blocks:
        lines = [line.strip() for line in block.split("\n") if line.strip()]
        if not lines:
            continue

        anchored = [line for line in lines if _has_time_word(line)]

        if len(anchored) >= 2:
            # 一段里有多行都带时间：按行拆成多条（典型课程表 / 待办清单）
            for index, line in enumerate(lines):
                if not _has_time_word(line):
                    continue
                extra = []
                # 把紧随其后、不带时间的行作为该条的备注
                for follower in lines[index + 1 :]:
                    if _has_time_word(follower):
                        break
                    extra.append(follower)
                draft, warns = _build_event(line, extra, base)
                warnings.extend(warns)
                if draft:
                    drafts.append(draft)
            continue

        # 只有一个时间锚点（或没有）：整段视为一条
        main_index = 0
        if anchored:
            main_index = lines.index(anchored[0])
        main_line = lines[main_index]
        extra_lines = [line for idx, line in enumerate(lines) if idx != main_index]

        # 名字不在本段里：主行只是"活动时间：…"这类属性行时，
        # 退回用整篇文档的第一行当标题（"12·5国际志愿者日主题活动通知"）
        hint = None
        if _RE_ATTR_LINE.match(main_line) and not any(_RE_NAME_LINE.match(line) for line in lines):
            if doc_headline and doc_headline != main_line and not _RE_ATTR_LINE.match(doc_headline):
                hint = doc_headline

        draft, warns = _build_event(main_line, extra_lines, base, title_hint=hint)
        warnings.extend(warns)
        if draft:
            drafts.append(draft)
        elif not anchored and not _RE_SECTION_HEAD.match(main_line.strip()):
            # 整篇只有一行且没有时间时，这行就是唯一线索，必须报出来；
            # 多段文档里的大标题则不必再提示"未识别"
            if len(blocks) == 1 or main_line.strip() != doc_headline:
                skipped_no_time.append(main_line[:30])

    # 去重（标题 + 开始时间相同视为同一条）
    seen: set[tuple[str, str]] = set()
    unique: list[ScheduleDraft] = []
    for draft in drafts:
        key = (draft.title, str(draft.start_time))
        if key in seen:
            continue
        seen.add(key)
        unique.append(draft)

    if skipped_no_time and not unique:
        # 一段都没提取出来：直接指出是哪段（原文行为，用户能据此改写）
        warnings.append(f"「{skipped_no_time[0]}」未识别到日期或时间，已跳过（可手动添加）")
    elif not unique and not warnings:
        warnings.append("未能从文本中识别出日程，请检查是否包含日期/时间信息")
    elif skipped_no_time and unique:
        # 长通知里大量"没有时间"的小节不值得逐条报错，合并成一条
        warnings.append(
            f"另有 {len(skipped_no_time)} 段文字没有日期/时间，已跳过（如「{skipped_no_time[0]}…」）"
        )

    return unique[:max_items], warnings