"""Pydantic 模型：请求/响应的 JSON 校验契约。

设计要点：
1. 所有写入型模型都设置 ``extra="forbid"``，多余字段会直接 422，避免前端脏数据落库；
2. 起止时间、提醒时长等在模型层做业务校验（结束必须晚于开始、时长上限、提醒范围）；
3. 时间字段使用 ``mode="before"`` 的宽松解析器，兼容 "2025-11-20 08:00"、"2025/11/20 8点" 等写法；
4. ``ScheduleDraft`` 用于承接大模型的原始输出，允许字段缺失，由 services/extractor 负责补全后再转成
   ``ScheduleCreate``（这样"模型输出不合规"不会直接变成 500）。
"""

from __future__ import annotations

import math
from datetime import date, datetime
from enum import Enum
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, computed_field, field_validator, model_validator

from .config import get_settings
from .utils.timeparse import parse_datetime_flexible

# 单条日程最长允许的时间跨度（天）
MAX_DURATION_DAYS = 31
# 提前提醒时长上限：7 天
MAX_REMIND_MINUTES = 7 * 24 * 60


class ScheduleType(str, Enum):
    """日程类型。前端/移动端展示中文，接口传输英文枚举值。"""

    COURSE = "course"
    HOMEWORK = "homework"
    TASK = "task"
    EXAM = "exam"
    ACTIVITY = "activity"
    OTHER = "other"


TYPE_LABELS: dict[ScheduleType, str] = {
    ScheduleType.COURSE: "课程",
    ScheduleType.HOMEWORK: "作业",
    ScheduleType.TASK: "任务",
    ScheduleType.EXAM: "考试",
    ScheduleType.ACTIVITY: "活动",
    ScheduleType.OTHER: "其他",
}

# 大模型可能返回的中文/近义词 → 标准枚举值
TYPE_ALIASES: dict[str, ScheduleType] = {
    "course": ScheduleType.COURSE,
    "class": ScheduleType.COURSE,
    "课程": ScheduleType.COURSE,
    "上课": ScheduleType.COURSE,
    "homework": ScheduleType.HOMEWORK,
    "assignment": ScheduleType.HOMEWORK,
    "作业": ScheduleType.HOMEWORK,
    "task": ScheduleType.TASK,
    "todo": ScheduleType.TASK,
    "任务": ScheduleType.TASK,
    "事项": ScheduleType.TASK,
    "考试": ScheduleType.EXAM,
    "exam": ScheduleType.EXAM,
    "test": ScheduleType.EXAM,
    "活动": ScheduleType.ACTIVITY,
    "activity": ScheduleType.ACTIVITY,
    "meeting": ScheduleType.ACTIVITY,
    "会议": ScheduleType.ACTIVITY,
    "其他": ScheduleType.OTHER,
    "other": ScheduleType.OTHER,
}


def coerce_schedule_type(value: Any) -> ScheduleType:
    """把任意类型输入（枚举/中英文/未知值）收敛为标准枚举，未知值归为 other。"""
    if isinstance(value, ScheduleType):
        return value
    if value is None:
        return ScheduleType.TASK
    text = str(value).strip().lower()
    return TYPE_ALIASES.get(text, ScheduleType.OTHER)


class ScheduleBase(BaseModel):
    """日程的核心字段（创建与读取共用）。"""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    title: str = Field(..., min_length=1, max_length=200, description="日程标题")
    type: ScheduleType = Field(default=ScheduleType.TASK, description="日程类型")
    start_time: datetime = Field(..., description="开始时间（本地时间，ISO8601）")
    end_time: datetime = Field(..., description="结束时间（本地时间，ISO8601）")
    location: str | None = Field(default=None, max_length=200, description="地点")
    notes: str | None = Field(default=None, max_length=2000, description="备注")
    remind_enabled: bool = Field(default=True, description="是否开启提醒")
    remind_minutes: int = Field(default=30, ge=0, le=MAX_REMIND_MINUTES, description="提前提醒分钟数")

    # ------------------------- 校验 -------------------------
    @field_validator("start_time", "end_time", mode="before")
    @classmethod
    def _parse_datetime(cls, value: Any) -> Any:
        """兼容多种时间写法；空字符串视为缺失（由必填校验给出明确报错）。"""
        if value is None or (isinstance(value, str) and not value.strip()):
            raise ValueError("时间不能为空，请提供 ISO8601 或 'YYYY-MM-DD HH:MM' 格式")
        parsed = parse_datetime_flexible(value)
        if parsed is None:
            raise ValueError(f"无法解析时间：{value!r}")
        return parsed

    @field_validator("title")
    @classmethod
    def _clean_title(cls, value: str) -> str:
        cleaned = " ".join(value.split())
        if not cleaned:
            raise ValueError("标题不能为空白")
        return cleaned

    @field_validator("location", "notes")
    @classmethod
    def _clean_optional_text(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        return cleaned or None

    @model_validator(mode="after")
    def _check_time_range(self) -> "ScheduleBase":
        """结束时间必须晚于开始时间，且跨度不超过上限。"""
        if self.end_time <= self.start_time:
            raise ValueError("结束时间必须晚于开始时间")
        if self.end_time - self.start_time > self.__class__._max_duration():
            raise ValueError(f"单条日程跨度不能超过 {MAX_DURATION_DAYS} 天")
        return self

    @staticmethod
    def _max_duration():
        from datetime import timedelta

        return timedelta(days=MAX_DURATION_DAYS)

    @computed_field  # type: ignore[prop-decorator]
    @property
    def duration_minutes(self) -> int:
        """时长（分钟），便于前端展示与排序。"""
        return int((self.end_time - self.start_time).total_seconds() // 60)

    @computed_field  # type: ignore[prop-decorator]
    @property
    def type_label(self) -> str:
        """类型的中文标签。"""
        return TYPE_LABELS[self.type]

    @computed_field  # type: ignore[prop-decorator]
    @property
    def remind_at(self) -> datetime | None:
        """提醒触发时刻（本地时间）；未开启提醒时为 None。"""
        if not self.remind_enabled:
            return None
        from datetime import timedelta

        return self.start_time - timedelta(minutes=self.remind_minutes)


class ScheduleCreate(ScheduleBase):
    """创建日程的请求体。"""

    extracted_by: Literal["llm", "heuristic", "manual"] = Field(default="manual", description="来源方式")
    source_snippet: str | None = Field(default=None, max_length=1000, description="原文片段")
    source_filename: str | None = Field(default=None, max_length=255, description="来源文件名")


class ScheduleUpdate(BaseModel):
    """局部更新日程；只提交需要修改的字段。"""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    title: str | None = Field(default=None, min_length=1, max_length=200)
    type: ScheduleType | None = None
    start_time: datetime | None = None
    end_time: datetime | None = None
    location: str | None = Field(default=None, max_length=200)
    notes: str | None = Field(default=None, max_length=2000)
    remind_enabled: bool | None = None
    remind_minutes: int | None = Field(default=None, ge=0, le=MAX_REMIND_MINUTES)

    @field_validator("start_time", "end_time", mode="before")
    @classmethod
    def _parse_optional_datetime(cls, value: Any) -> Any:
        if value is None or (isinstance(value, str) and not value.strip()):
            return None
        parsed = parse_datetime_flexible(value)
        if parsed is None:
            raise ValueError(f"无法解析时间：{value!r}")
        return parsed

    @field_validator("title")
    @classmethod
    def _clean_title(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = " ".join(value.split())
        if not cleaned:
            raise ValueError("标题不能为空白")
        return cleaned

    @model_validator(mode="after")
    def _check_partial_range(self) -> "ScheduleUpdate":
        """当同时提交起止时间时先做一次基本校验；只提交其一时由路由层合并后再校验。"""
        if self.start_time and self.end_time and self.end_time <= self.start_time:
            raise ValueError("结束时间必须晚于开始时间")
        return self

    def fields_set(self) -> set[str]:
        """实际提交的字段集合（区分 "提交了 null" 与 "没提交"）。"""
        return set(self.model_fields_set)


class ScheduleRead(ScheduleBase):
    """日程响应体。"""

    model_config = ConfigDict(extra="forbid", from_attributes=True, str_strip_whitespace=True)

    id: int
    extracted_by: str = "manual"
    source_snippet: str | None = None
    source_filename: str | None = None
    created_at: datetime
    updated_at: datetime


class ScheduleDraft(BaseModel):
    """大模型/启发式提取出的"草稿"。

    该模型刻意宽松：字段可缺失、类型可乱，抽出后由提取服务补全并转成 ScheduleCreate，
    这样单个字段异常不会导致整个提取请求失败。
    """

    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)

    title: str = ""
    type: Any = "task"
    start_time: Any = None
    end_time: Any = None
    location: Any = None
    notes: Any = None
    remind_enabled: Any = True
    remind_minutes: Any = None
    source_snippet: Any = None


class ExtractTextRequest(BaseModel):
    """粘贴文本提取请求。"""

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    text: str = Field(..., min_length=1, max_length=50000, description="原始日程文本")
    save: bool = Field(default=False, description="是否提取后直接入库")
    default_date: str | None = Field(
        default=None,
        max_length=32,
        description="文本中缺少年份/日期时使用的基准日期，如 2025-11-17（默认今天）",
    )


class FieldError(BaseModel):
    """单个字段的校验错误。"""

    loc: list[str | int] = Field(default_factory=list)
    msg: str
    type: str = "value_error"


class ValidationReport(BaseModel):
    """JSON 校验结果（供前端表单实时校验 / 联调排查使用）。"""

    ok: bool
    errors: list[FieldError] = Field(default_factory=list)
    normalized: dict[str, Any] | None = None


class ExtractionStats(BaseModel):
    """提取过程的可观测信息。"""

    engine: Literal["llm", "heuristic"] = "heuristic"
    model: str | None = None
    elapsed_ms: int = 0
    char_count: int = 0
    truncated: bool = False


class RejectedDraft(BaseModel):
    """被拒绝的候选项及原因。"""

    raw: dict[str, Any]
    reason: str


class ExtractionResult(BaseModel):
    """提取接口的统一返回。"""

    items: list[ScheduleCreate] = Field(default_factory=list)
    rejected: list[RejectedDraft] = Field(default_factory=list)
    warnings: list[str] = Field(default_factory=list)
    stats: ExtractionStats = Field(default_factory=ExtractionStats)
    saved: list[ScheduleRead] = Field(default_factory=list)


class BulkCreateRequest(BaseModel):
    """批量入库请求（提取结果一键保存时使用）。"""

    model_config = ConfigDict(extra="forbid")

    items: list[ScheduleCreate] = Field(..., min_length=1, max_length=200)


class SchedulesPage(BaseModel):
    """日程分页列表。"""

    total: int
    items: list[ScheduleRead]


class TypeOption(BaseModel):
    """类型下拉项。"""

    value: ScheduleType
    label: str


class MetaOut(BaseModel):
    """系统元信息，供前端渲染下拉框、限制提示。"""

    app_name: str
    version: str
    tz_name: str
    llm_enabled: bool
    llm_model: str
    types: list[TypeOption]
    max_remind_minutes: int = MAX_REMIND_MINUTES
    max_upload_bytes: int
    max_duration_days: int = MAX_DURATION_DAYS
    accepted_file_types: list[str] = Field(default_factory=lambda: [".txt", ".docx", ".pdf"])
    # 第 1 周起始日期：未配置时为 None，前端必须显示【待确认】而不是自己补一个日期
    term_start_date: date | None = None


class HealthOut(BaseModel):
    status: Literal["ok"] = "ok"
    version: str
    llm_enabled: bool
    database: str


# ---------------------------------------------------------------------- #
# 课表解析（教务系统 PDF）
# ---------------------------------------------------------------------- #
class TimetableRowOut(BaseModel):
    """课表里的一门课。

    字段与"课程表字段清单"一致：课程名 / 起止周 / 单双周 / 星期 / 起止时间 / 教室 / 教师。
    任何一项在原文里没有依据时，对应字段为 ``None`` 并出现在 ``pending`` 中（【待确认】），
    绝不填充默认值。
    """

    title: str
    weekday: int | None = None
    weekday_label: str = "【待确认】"
    period_start: int | None = None
    period_end: int | None = None
    period_label: str = "【待确认】"
    weeks_text: str = ""
    week_start: int | None = None
    week_end: int | None = None
    week_parity: str = "all"
    location: str | None = None
    campus: str | None = None
    teacher: str | None = None
    teaching_class: str | None = None
    start_time: str | None = Field(default=None, description="HH:MM；未提供节次时间对照时为 None")
    end_time: str | None = None
    pending: list[str] = Field(default_factory=list, description="待确认的字段名")


class TimetableParseOut(BaseModel):
    """课表解析结果：供前端渲染"核对表格"，确认后再生成日程。"""

    rows: list[TimetableRowOut] = Field(default_factory=list)
    warnings: list[str] = Field(default_factory=list)
    notes: list[str] = Field(default_factory=list)
    page_count: int = 0
    fragment_count: int = 0
    needs_confirm: bool = Field(default=True, description="解析结果需人工核对后才能入库")


class TimetableRowIn(BaseModel):
    """导入课表时提交的一行（前端把核对过的解析结果原样回传即可）。"""

    model_config = {"extra": "forbid"}

    title: str = Field(min_length=1, max_length=200)
    weekday: int | None = Field(default=None, ge=1, le=7)
    weeks_text: str | None = Field(default=None, max_length=40)
    week_start: int | None = Field(default=None, ge=1, le=30)
    week_end: int | None = Field(default=None, ge=1, le=30)
    week_parity: Literal["all", "odd", "even"] = "all"
    start_time: str | None = Field(default=None, max_length=8, description="HH:MM")
    end_time: str | None = Field(default=None, max_length=8, description="HH:MM")
    location: str | None = Field(default=None, max_length=200)
    teacher: str | None = Field(default=None, max_length=100)
    teaching_class: str | None = Field(default=None, max_length=200)


class TimetableImportRequest(BaseModel):
    """把课表行展开成具体日程并入库。

    要求：第 1 周起始日期已知、每行都有星期/周次/起止时间。
    缺任何一项的行会被跳过并给出原因，**不会**用默认值补齐。
    """

    model_config = {"extra": "forbid"}

    rows: list[TimetableRowIn] = Field(min_length=1)
    term_start_date: date | None = Field(
        default=None, description="不传则用设置里的第 1 周起始日期"
    )
    type: ScheduleType = ScheduleType.COURSE
    remind_enabled: bool = True
    remind_minutes: int = Field(default=15, ge=0, le=MAX_REMIND_MINUTES)
    source_filename: str | None = Field(default=None, max_length=255)


class SkippedRowOut(BaseModel):
    """被跳过的一行及原因（例如"时间待确认"）。"""

    title: str
    reason: str


class TimetableImportOut(BaseModel):
    """导入结果：展开成多少次、实际写入多少、跳过哪些。"""

    created: int = 0
    duplicates: int = 0
    occurrences: int = 0
    skipped: list[SkippedRowOut] = Field(default_factory=list)
    term_start_date: date | None = None


def clamp_remind_minutes(value: Any, *, fallback: int = 30) -> int:
    """把来源不可信的提醒分钟数裁剪到合法区间，非数字时回落到默认值。"""
    try:
        minutes = int(value)
    except (TypeError, ValueError):
        return fallback
    if math.isnan(minutes) if isinstance(minutes, float) else False:  # pragma: no cover
        return fallback
    return max(0, min(minutes, MAX_REMIND_MINUTES))


def settings_snapshot() -> dict[str, Any]:
    """调试用：输出与校验相关的配置。"""
    s = get_settings()
    return {
        "max_upload_bytes": s.max_upload_bytes,
        "max_remind_minutes": MAX_REMIND_MINUTES,
        "max_duration_days": MAX_DURATION_DAYS,
        "tz_name": s.tz_name,
    }