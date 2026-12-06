"""提取编排层：把"原始文本"变成"可入库的日程列表"。

流程：
    文本归一化 → 截断 → 调大模型（或降级到规则提取）
        → 宽松解析每一条候选 → 补全/纠错 → Pydantic 严格校验
        → 汇总 items / rejected / warnings

这一层是"脏数据"的唯一入口，因此所有字段都在这里做一次清洗，
保证下游（数据库、前端、ICS 导出）拿到的都是合法的 ScheduleCreate。
"""

from __future__ import annotations

import json
import logging
import time
from datetime import date, datetime, timedelta
from typing import Any

from pydantic import ValidationError

from ..config import get_settings
from ..schemas import (
    MAX_REMIND_MINUTES,
    ExtractionResult,
    ExtractionStats,
    RejectedDraft,
    ScheduleCreate,
    ScheduleDraft,
    ScheduleType,
    clamp_remind_minutes,
    coerce_schedule_type,
)
from ..utils.timeparse import parse_datetime_flexible
from . import heuristics
from .documents import normalize_text
from .llm import LLMClient, LLMError, loads_json_relaxed

logger = logging.getLogger(__name__)

# 没有给出提醒时长时，按类型取默认值（分钟）
DEFAULT_REMIND_BY_TYPE = {
    ScheduleType.COURSE: 15,
    ScheduleType.HOMEWORK: 1440,
    ScheduleType.EXAM: 1440,
    ScheduleType.ACTIVITY: 30,
    ScheduleType.TASK: 30,
    ScheduleType.OTHER: 15,
}

DEFAULT_DURATION_BY_TYPE = {
    ScheduleType.COURSE: 95,
    ScheduleType.HOMEWORK: 60,
    ScheduleType.EXAM: 120,
    ScheduleType.ACTIVITY: 90,
    ScheduleType.TASK: 60,
    ScheduleType.OTHER: 60,
}

MAX_ITEMS_PER_EXTRACTION = 60

# ---------------------------------------------------------------------- #
# Prompt：约束模型只输出 JSON，并把"缺信息时怎么办"写清楚
# ---------------------------------------------------------------------- #
SYSTEM_PROMPT = """你是一个严谨的日程信息抽取引擎。用户会给你一段中文（或中英混排）的文本，
其中可能包含课程表、作业通知、会议安排、考试安排等。你必须抽取出所有明确的日程事项。

【输出格式】只输出一个 JSON 对象，不要输出解释、不要用 Markdown 代码块包裹：
{"items": [ { ... }, { ... } ]}

【每个 item 的字段】
- title: string，必填，简洁的中文标题（如"高等数学"、"提交操作系统实验报告3"），不要把时间、地点写进标题
- type: string，必填，只能是 course / homework / task / exam / activity / other 之一
- start_time: string，必填，格式严格为 "YYYY-MM-DD HH:MM"（24 小时制，本地时间）
- end_time: string，必填，格式同上，必须晚于 start_time
- location: string 或 null，地点（教室、楼栋房间号、线上会议链接等）
- notes: string 或 null，备注（任课教师、提交方式、需要携带的物品、分值等）
- remind_enabled: boolean，是否需要提醒，默认 true
- remind_minutes: integer，提前多少分钟提醒；考试/作业默认 1440，课程默认 15，其他默认 30；范围 0-10080

【抽取规则】
1. 相对日期（今天/明天/后天/本周五/下周一）必须基于【当前日期】换算成绝对日期，并在 notes 里保留原始表述。
2. 只有日期没有时刻时：课程用 08:00-09:40；考试用 09:00-11:00；其他用 09:00-10:00。
3. 只给出结束/截止时刻（如"截止 11月20日 23:59"）时：end_time = 截止时刻，start_time = 截止时刻前 30 分钟，
   并在 notes 中写明"截止时间：..."。
4. 只给出开始时间时：课程 +95 分钟，考试 +120 分钟，其他 +60 分钟。
5. "第3-4节"按高校常见节次换算：第1节 08:00，第2节 08:55，第3节 10:00，第4节 10:55，
   第5节 14:00，第6节 14:55，第7节 16:00，第8节 16:55，第9节 19:00，第10节 19:55。
6. 一段文本里有多个事项就输出多个 item；不要合并不同日期的课程。
7. 绝对不要编造文本中不存在的时间或地点；无法确定就填 null（title/type/start_time/end_time 除外）。
8. 标题使用原文中的中文表述，不要翻译、不要加书名号。
9. 活动/会议/讲座类：title 必须是**活动本身的名字**（如"迎新晚会""社团招新""安全教育讲座"），
   不能只写"活动""会议""通知""班会"这类类型词；"【活动】""活动名称：""主题："只是标签，不是名字。
   地点要从"地点：xxx""在xxx举办"之类的表述里抽取到 location，不要留在 title 里。
10. 最多输出 60 条。"""


def build_user_prompt(text: str, base_date: date) -> str:
    """拼接用户提示词，把"当前日期"明确告知模型，避免相对日期算错。"""
    weekday_cn = "一二三四五六日"[base_date.weekday()]
    return (
        f"【当前日期】{base_date.isoformat()}（星期{weekday_cn}），时区 Asia/Shanghai\n"
        f"【待抽取文本】\n<<<\n{text}\n>>>\n\n"
        "请输出 JSON。"
    )


# ---------------------------------------------------------------------- #
# 字段清洗
# ---------------------------------------------------------------------- #
_TITLE_KEYS = ("title", "summary", "name", "event", "标题", "名称", "事项")
_START_KEYS = ("start_time", "start", "begin", "begin_time", "starttime", "开始时间", "开始", "起始时间")
_END_KEYS = ("end_time", "end", "finish", "finish_time", "endtime", "结束时间", "结束", "截止时间", "deadline", "due")
_TYPE_KEYS = ("type", "category", "类型")
_LOCATION_KEYS = ("location", "place", "room", "venue", "地点", "教室", "场地")
_NOTES_KEYS = ("notes", "note", "description", "desc", "remark", "detail", "备注", "说明", "详情")
_REMIND_ENABLED_KEYS = ("remind_enabled", "remind", "need_remind", "提醒", "是否提醒")
_REMIND_MINUTES_KEYS = ("remind_minutes", "advance_minutes", "remind_before", "remindbefore", "提前提醒", "提前分钟", "提前提醒分钟")


def _pick(raw: dict[str, Any], keys: tuple[str, ...]) -> Any:
    """按候选键名取值（忽略大小写与下划线差异）。"""
    normalized = {str(k).strip().lower().replace("-", "_"): v for k, v in raw.items()}
    for key in keys:
        if key.lower() in normalized:
            value = normalized[key.lower()]
            if value not in (None, ""):
                return value
    return None


def _as_text(value: Any, limit: int) -> str | None:
    """把任意值转成受长度限制的字符串。"""
    if value is None:
        return None
    if isinstance(value, (list, tuple)):
        value = "、".join(str(v) for v in value if v not in (None, ""))
    if isinstance(value, dict):
        value = json.dumps(value, ensure_ascii=False)
    text = str(value).strip()
    return text[:limit] if text else None


def _as_bool(value: Any, default: bool = True) -> bool:
    """兼容 true/"true"/"是"/1/"否"/0 等写法。"""
    if value is None:
        return default
    if isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    if text in ("false", "0", "no", "n", "否", "不", "关闭", "off", "none", "null"):
        return False
    if text in ("true", "1", "yes", "y", "是", "开启", "on"):
        return True
    return default


def _is_date_only(value: Any) -> bool:
    """判断原始时间串是否"只有日期没有时刻"。"""
    if isinstance(value, (datetime, date)):
        return not isinstance(value, datetime) or (value.hour == 0 and value.minute == 0)
    if not isinstance(value, str):
        return False
    text = value.strip()
    if not text:
        return False
    # 含冒号 / "点" / "时" 才认为带时刻
    if any(token in text for token in (":", "：", "点", "时")):
        return False
    return True


def draft_from_raw(raw: Any) -> ScheduleDraft | None:
    """把大模型返回的一条 JSON 转成 ScheduleDraft（字段缺失也能吃下）。"""
    if isinstance(raw, str):
        return ScheduleDraft(title=raw)
    if not isinstance(raw, dict):
        return None

    return ScheduleDraft(
        title=_as_text(_pick(raw, _TITLE_KEYS), 200) or "",
        type=_pick(raw, _TYPE_KEYS) or "task",
        start_time=_pick(raw, _START_KEYS),
        end_time=_pick(raw, _END_KEYS),
        location=_as_text(_pick(raw, _LOCATION_KEYS), 200),
        notes=_as_text(_pick(raw, _NOTES_KEYS), 2000),
        remind_enabled=_as_bool(_pick(raw, _REMIND_ENABLED_KEYS), True),
        remind_minutes=_pick(raw, _REMIND_MINUTES_KEYS),
        source_snippet=None,
    )


def normalize_draft(
    draft: ScheduleDraft,
    *,
    base_date: date,
    source_snippet: str | None = None,
    engine: str = "llm",
) -> ScheduleCreate:
    """补全并纠正一条草稿，返回通过严格校验的 ScheduleCreate。

    任何字段异常都会抛 ValueError / ValidationError，由调用方记录为 rejected。
    """
    schedule_type = coerce_schedule_type(draft.type)
    raw_start = draft.start_time
    raw_end = draft.end_time

    start = parse_datetime_flexible(raw_start)
    if start is None:
        raise ValueError("缺少可解析的开始时间")

    # 只有日期没有时刻 → 按类型补默认时段，避免出现 00:00 的"幽灵日程"
    if _is_date_only(raw_start):
        if schedule_type == ScheduleType.COURSE:
            start = start.replace(hour=8, minute=0)
        elif schedule_type == ScheduleType.EXAM:
            start = start.replace(hour=9, minute=0)
        else:
            start = start.replace(hour=9, minute=0)

    end = parse_datetime_flexible(raw_end)
    if end is None:
        end = start + timedelta(minutes=DEFAULT_DURATION_BY_TYPE[schedule_type])
    if end <= start:
        # 模型把结束写得早于开始时，用类型默认时长纠正，而不是直接丢弃
        end = start + timedelta(minutes=DEFAULT_DURATION_BY_TYPE[schedule_type])
    if end - start > timedelta(days=31):
        end = start + timedelta(days=1)

    title = (draft.title or "").strip()
    if not title:
        raise ValueError("缺少标题")

    remind_minutes = draft.remind_minutes
    if remind_minutes is None:
        remind_minutes = DEFAULT_REMIND_BY_TYPE[schedule_type]
    else:
        remind_minutes = clamp_remind_minutes(remind_minutes, fallback=DEFAULT_REMIND_BY_TYPE[schedule_type])

    notes = draft.notes
    if isinstance(raw_end, str) and ("截止" in raw_end or "deadline" in raw_end.lower()):
        notes = f"{notes}；截止时间：{raw_end}" if notes else f"截止时间：{raw_end}"

    payload = {
        "title": title[:200],
        "type": schedule_type.value,
        "start_time": start,
        "end_time": end,
        "location": (draft.location or None) and str(draft.location)[:200],
        "notes": (notes or None) and str(notes)[:2000],
        "remind_enabled": _as_bool(draft.remind_enabled, True),
        "remind_minutes": min(remind_minutes, MAX_REMIND_MINUTES),
        "extracted_by": engine if engine in ("llm", "heuristic") else "manual",
        "source_snippet": (source_snippet or None) and source_snippet[:1000],
        "source_filename": None,
    }
    return ScheduleCreate(**payload)


def _validation_reason(exc: ValidationError) -> str:
    """把 Pydantic 的错误压缩成一句可读的原因。"""
    parts: list[str] = []
    for error in exc.errors()[:3]:
        loc = ".".join(str(item) for item in error.get("loc", ())) or "字段"
        parts.append(f"{loc}: {error.get('msg', '校验失败')}")
    return "；".join(parts) or "字段校验失败"


def _extract_items(payload: Any) -> list[Any]:
    """兼容模型直接返回数组 / {"items": [...]} / {"schedules": [...]} / 单条对象。"""
    if isinstance(payload, list):
        return payload
    if isinstance(payload, dict):
        for key in ("items", "schedules", "events", "data", "result", "list"):
            value = payload.get(key)
            if isinstance(value, list):
                return value
            if isinstance(value, dict):
                return [value]
        # 单条日程对象
        if any(key in payload for key in ("title", "summary", "name", "标题")):
            return [payload]
    return []


def _assemble(
    drafts: list[ScheduleDraft],
    *,
    raw_items: list[Any] | None,
    base_date: date,
    text: str,
    warnings: list[str],
    engine: str,
) -> tuple[list[ScheduleCreate], list[RejectedDraft]]:
    """统一做补全 + 校验 + 去重。"""
    items: list[ScheduleCreate] = []
    rejected: list[RejectedDraft] = []
    seen: set[tuple[str, str]] = set()

    for index, draft in enumerate(drafts):
        snippet = draft.source_snippet or text[:500]
        try:
            item = normalize_draft(draft, base_date=base_date, source_snippet=snippet, engine=engine)
        except (ValueError, ValidationError) as exc:
            reason = _validation_reason(exc) if isinstance(exc, ValidationError) else str(exc)
            raw = raw_items[index] if raw_items and index < len(raw_items) else {"title": draft.title}
            rejected.append(RejectedDraft(raw=raw if isinstance(raw, dict) else {"raw": raw}, reason=reason))
            continue

        key = (item.title, item.start_time.isoformat(timespec="minutes"))
        if key in seen:
            continue
        seen.add(key)
        items.append(item)

    if rejected:
        warnings.append(f"有 {len(rejected)} 条候选未通过校验，已跳过（详见 rejected 字段）")
    return items, rejected


def _truncate_text(text: str, limit: int) -> tuple[str, bool]:
    """超长文本按行截断，尽量不切断语义。"""
    if len(text) <= limit:
        return text, False
    cut = text[:limit]
    newline = cut.rfind("\n")
    if newline > limit * 0.6:
        cut = cut[:newline]
    return cut, True


async def extract_from_text(
    text: str,
    *,
    base_date: date | None = None,
    filename: str | None = None,
) -> ExtractionResult:
    """核心入口：文本 → ExtractionResult（不落库，落库由路由层决定）。"""
    settings = get_settings()
    started = time.perf_counter()
    today = base_date or date.today()
    warnings: list[str] = []

    normalized = normalize_text(text)
    if not normalized:
        return ExtractionResult(
            items=[],
            warnings=["文本内容为空"],
            stats=ExtractionStats(char_count=0),
        )

    clipped, truncated = _truncate_text(normalized, settings.llm_max_input_chars)
    if truncated:
        warnings.append(f"文本过长，仅解析前 {settings.llm_max_input_chars} 个字符")

    # ---------------- 1. 尝试大模型 ----------------
    if settings.llm_enabled:
        try:
            client = LLMClient(settings)
            result = await client.chat_json(
                system_prompt=SYSTEM_PROMPT,
                user_prompt=build_user_prompt(clipped, today),
            )
            payload = loads_json_relaxed(result.text)
            raw_items = _extract_items(payload)
            if not raw_items:
                warnings.append("大模型未返回任何日程，已用本地规则再解析一次")
                raise LLMError("empty items")

            drafts = [d for d in (draft_from_raw(raw) for raw in raw_items) if d is not None]
            items, rejected = _assemble(
                drafts,
                raw_items=raw_items,
                base_date=today,
                text=normalized,
                warnings=warnings,
                engine="llm",
            )
            stats = ExtractionStats(
                engine="llm",
                model=result.model,
                elapsed_ms=int((time.perf_counter() - started) * 1000),
                char_count=len(normalized),
                truncated=truncated,
            )
            if filename and items:
                warnings.append(f"来源文件：{filename}")
            if not items:
                warnings.append("大模型输出没有可用日程，已用本地规则再解析一次")
                raise LLMError("no valid items")
            return ExtractionResult(items=items, rejected=rejected, warnings=warnings, stats=stats)
        except (LLMError, ValidationError) as exc:
            # 大模型不可用时不让整个请求失败，降级到规则提取
            logger.warning("LLM 提取失败，降级为规则提取: %s", exc)
            warnings.append(f"大模型不可用（{exc}），已使用本地规则提取，结果可能不完整")
    else:
        warnings.append("未配置 LLM_API_KEY，当前使用本地规则提取；配置后可获得更准确的结果")

    # ---------------- 2. 规则提取（降级 / 无 Key） ----------------
    drafts, rule_warnings = heuristics.extract_with_rules(clipped, base_date=today)
    warnings.extend(rule_warnings)
    raw_items = [
        {"title": d.title, "start_time": d.start_time, "end_time": d.end_time, "type": d.type} for d in drafts
    ]
    items, rejected = _assemble(
        drafts,
        raw_items=raw_items,
        base_date=today,
        text=normalized,
        warnings=warnings,
        engine="heuristic",
    )

    stats = ExtractionStats(
        engine="heuristic",
        model=None,
        elapsed_ms=int((time.perf_counter() - started) * 1000),
        char_count=len(normalized),
        truncated=truncated,
    )
    return ExtractionResult(items=items, rejected=rejected, warnings=warnings, stats=stats)