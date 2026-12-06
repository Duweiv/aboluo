"""大模型分支测试。

真实调用需要 API Key，这里用 monkeypatch 替换 LLMClient.chat_json，
重点验证"模型输出脏数据 → 补全 → 严格校验"这条链路是否健壮。
"""

from __future__ import annotations

import asyncio
import json
from datetime import date

import pytest

from app.config import Settings
from app.services import extractor
from app.services.llm import LLMError, LLMResult, loads_json_relaxed


class FakeClient:
    """伪造的 LLM 客户端：返回预设文本或抛错。"""

    def __init__(self, text: str | None = None, error: Exception | None = None, settings=None):
        self.text = text
        self.error = error

    async def chat_json(self, **_kwargs):
        if self.error:
            raise self.error
        return LLMResult(text=self.text, model="fake-model")


@pytest.fixture()
def enable_llm(monkeypatch):
    """让 settings.llm_enabled 为真。"""
    settings = Settings(llm_api_key="test-key", llm_model="fake-model")
    monkeypatch.setattr(extractor, "get_settings", lambda: settings)
    return settings


def _run(coro):
    return asyncio.run(coro)


MESSY_OUTPUT = json.dumps(
    {
        "items": [
            {
                "title": "  数据结构  ",
                "type": "课程",
                "start_time": "2025-11-18 08:00",
                "end_time": "2025-11-18 09:40",
                "地点": "教学楼A205",
                "notes": ["带教材", "做习题"],
                "remind_minutes": "30",
            },
            {
                "summary": "操作系统作业3",
                "category": "作业",
                "start": "2025-11-20",
                "due": "2025-11-20 23:59",
                "地点": None,
                "提醒": "是",
                "提前提醒": 999999,
            },
            {
                # 结束早于开始：应被自动纠正为默认时长而不是丢弃
                "title": "英语听力测试",
                "type": "exam",
                "start_time": "2025-11-21 14:00",
                "end_time": "2025-11-21 13:00",
            },
            {
                # 缺少标题：应进入 rejected
                "type": "task",
                "start_time": "2025-11-22 10:00",
                "end_time": "2025-11-22 11:00",
            },
        ]
    },
    ensure_ascii=False,
)


def test_llm_items_are_normalized(enable_llm, monkeypatch):
    monkeypatch.setattr(extractor, "LLMClient", lambda _settings: FakeClient(MESSY_OUTPUT))

    result = _run(extractor.extract_from_text("随便一段课表文本", base_date=date(2025, 11, 17)))

    assert result.stats.engine == "llm"
    assert result.stats.model == "fake-model"
    assert len(result.items) == 3
    assert len(result.rejected) == 1

    course = result.items[0]
    assert course.title == "数据结构"
    assert course.type.value == "course"
    assert course.location == "教学楼A205"
    assert course.notes == "带教材、做习题"
    assert course.remind_minutes == 30

    homework = result.items[1]
    assert homework.type.value == "homework"
    # 只有日期时补默认 09:00；截止时间 23:59 作为结束时间
    assert homework.start_time.hour == 9
    assert homework.end_time.strftime("%H:%M") == "23:59"
    # 超范围提醒被裁剪到上限
    assert homework.remind_minutes <= 10080
    assert homework.remind_enabled is True

    exam = result.items[2]
    assert exam.type.value == "exam"
    # 结束早于开始时按默认时长纠正（考试 120 分钟）
    assert exam.end_time > exam.start_time
    assert int((exam.end_time - exam.start_time).total_seconds() // 60) == 120


def test_llm_failure_falls_back_to_rules(enable_llm, monkeypatch):
    monkeypatch.setattr(extractor, "LLMClient", lambda _settings: FakeClient(error=LLMError("网络异常")))

    result = _run(
        extractor.extract_from_text(
            "高等数学 周一 第3-4节 教学楼A301",
            base_date=date(2025, 11, 17),
        )
    )
    assert result.stats.engine == "heuristic"
    assert result.items
    assert any("大模型不可用" in warning for warning in result.warnings)


def test_empty_llm_items_falls_back(enable_llm, monkeypatch):
    monkeypatch.setattr(extractor, "LLMClient", lambda _settings: FakeClient('{"items": []}'))

    result = _run(
        extractor.extract_from_text(
            "小组会议 2025-11-19 14:00-15:00 图书馆",
            base_date=date(2025, 11, 17),
        )
    )
    assert result.stats.engine == "heuristic"
    assert result.items


def test_llm_accepts_bare_array(enable_llm, monkeypatch):
    payload = json.dumps(
        [{"title": "班会", "type": "activity", "start_time": "2025-11-21 15:30", "end_time": "2025-11-21 16:30"}],
        ensure_ascii=False,
    )
    monkeypatch.setattr(extractor, "LLMClient", lambda _settings: FakeClient(payload))

    result = _run(extractor.extract_from_text("班会通知", base_date=date(2025, 11, 17)))
    assert len(result.items) == 1
    assert result.items[0].type.value == "activity"


# ---------------------------------------------------------------------- #
# JSON 宽松解析
# ---------------------------------------------------------------------- #
@pytest.mark.parametrize(
    "raw",
    [
        '```json\n{"items": []}\n```',
        "```\n{\"items\": []}\n```",
        '好的，以下是结果：{"items": []} 希望有帮助',
        '{"items": [],}',
        '{"items": []} // 注释',
    ],
)
def test_loads_json_relaxed_tolerates_noise(raw):
    assert loads_json_relaxed(raw) == {"items": []}


def test_loads_json_relaxed_rejects_garbage():
    with pytest.raises(LLMError):
        loads_json_relaxed("这里没有任何 JSON")


def test_llm_disabled_uses_rules(monkeypatch):
    """没有 API Key 时不应该尝试请求模型。"""
    settings = Settings(llm_api_key="")
    monkeypatch.setattr(extractor, "get_settings", lambda: settings)
    result = _run(extractor.extract_from_text("明天 10:00 交实验报告", base_date=date(2025, 11, 17)))
    assert result.stats.engine == "heuristic"
    assert any("未配置 LLM_API_KEY" in warning for warning in result.warnings)