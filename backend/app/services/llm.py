"""大模型客户端（OpenAI Chat Completions 兼容协议）。

之所以自己用 httpx 实现而不引入 openai SDK：
* 只需要一个 JSON 补全能力，依赖越少越好；
* 便于兼容 DeepSeek / 通义千问 / Moonshot / 本地 vLLM / Ollama 等"同一个协议"的服务，
  只要改 LLM_BASE_URL + LLM_MODEL 即可。

参考实现思路：OpenAI Chat Completions 规范
https://platform.openai.com/docs/api-reference/chat  （HTTP 结构）
DeepSeek 兼容文档 https://api-docs.deepseek.com/
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
from dataclasses import dataclass, field
from typing import Any

import httpx

from ..config import Settings, get_settings

logger = logging.getLogger(__name__)


class LLMError(Exception):
    """大模型调用失败（网络、鉴权、返回格式等）。"""

    def __init__(self, message: str, *, retryable: bool = False):
        super().__init__(message)
        self.message = message
        self.retryable = retryable


@dataclass
class LLMResult:
    """一次补全的结果。"""

    text: str
    model: str
    usage: dict[str, Any] = field(default_factory=dict)


class LLMClient:
    """极简 Chat Completions 客户端，强制 JSON 输出并做二次解析。"""

    def __init__(self, settings: Settings | None = None):
        self.settings = settings or get_settings()

    # ------------------------------------------------------------------ #
    # 公开方法
    # ------------------------------------------------------------------ #
    async def chat_json(
        self,
        *,
        system_prompt: str,
        user_prompt: str,
        max_retries: int = 2,
    ) -> LLMResult:
        """请求模型并解析出 JSON 对象/数组。

        先尝试 ``response_format={"type": "json_object"}``（OpenAI/DeepSeek 支持）；
        若服务端不支持（返回 4xx），退回普通模式；仍失败则从文本中抽取 JSON。
        """
        if not self.settings.llm_enabled:
            raise LLMError("未配置 LLM_API_KEY，已启用本地规则提取", retryable=False)

        use_json_mode = True
        last_error: LLMError | None = None

        for attempt in range(1, max_retries + 1):
            try:
                result = await self._post_chat(system_prompt, user_prompt, json_mode=use_json_mode)
                return result
            except LLMError as exc:
                last_error = exc
                # 服务端不支持 response_format：关闭 json_mode 后立刻重试
                if use_json_mode and "response_format" in exc.message.lower():
                    use_json_mode = False
                    continue
                if exc.retryable and attempt < max_retries:
                    await asyncio.sleep(min(2 ** attempt, 4))
                    continue
                break

        raise last_error or LLMError("大模型调用失败")

    # ------------------------------------------------------------------ #
    # 内部实现
    # ------------------------------------------------------------------ #
    async def _post_chat(self, system_prompt: str, user_prompt: str, *, json_mode: bool) -> LLMResult:
        url = self.settings.llm_base_url.rstrip("/") + "/chat/completions"
        payload: dict[str, Any] = {
            "model": self.settings.llm_model,
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            "temperature": self.settings.llm_temperature,
            "stream": False,
        }
        if json_mode:
            payload["response_format"] = {"type": "json_object"}

        headers = {
            "Authorization": f"Bearer {self.settings.llm_api_key}",
            "Content-Type": "application/json",
        }

        try:
            async with httpx.AsyncClient(timeout=self.settings.llm_timeout) as client:
                response = await client.post(url, json=payload, headers=headers)
        except httpx.TimeoutException as exc:
            raise LLMError(f"大模型请求超时（{self.settings.llm_timeout}s）", retryable=True) from exc
        except httpx.HTTPError as exc:
            raise LLMError(f"无法连接大模型服务：{exc}", retryable=True) from exc

        if response.status_code == 401:
            raise LLMError("大模型鉴权失败（LLM_API_KEY 无效）", retryable=False)
        if response.status_code == 400 and "response_format" in response.text.lower():
            raise LLMError("该模型不支持 response_format=json_object", retryable=False)
        if response.status_code >= 500:
            raise LLMError(f"大模型服务异常（HTTP {response.status_code}）", retryable=True)
        if response.status_code >= 400:
            raise LLMError(
                f"大模型请求失败（HTTP {response.status_code}）：{_truncate(response.text, 300)}",
                retryable=False,
            )

        try:
            data = response.json()
        except ValueError as exc:
            raise LLMError("大模型返回的不是合法 JSON 响应体", retryable=True) from exc

        try:
            content = data["choices"][0]["message"]["content"]
        except (KeyError, IndexError, TypeError) as exc:
            raise LLMError(f"大模型响应结构异常：{_truncate(json.dumps(data, ensure_ascii=False), 300)}") from exc

        if not isinstance(content, str) or not content.strip():
            raise LLMError("大模型返回内容为空")

        return LLMResult(text=content, model=data.get("model") or self.settings.llm_model, usage=data.get("usage") or {})


# ---------------------------------------------------------------------- #
# JSON 宽松解析工具：模型常在 JSON 外包代码块、加注释、用中文标点
# ---------------------------------------------------------------------- #
_FENCE_RE = re.compile(r"^\s*```(?:json)?\s*|\s*```\s*$", re.IGNORECASE)


def _truncate(text: str, limit: int) -> str:
    return text if len(text) <= limit else text[:limit] + "…"


def _strip_fence(text: str) -> str:
    """去掉 ```json ... ``` 包裹。"""
    stripped = text.strip()
    if stripped.startswith("```"):
        stripped = _FENCE_RE.sub("", stripped, count=2).strip()
        # 处理只有开头围栏的情况
        if stripped.startswith("```"):
            stripped = stripped[3:].strip()
        if stripped.endswith("```"):
            stripped = stripped[:-3].strip()
        if stripped.lower().startswith("json"):
            stripped = stripped[4:].strip()
    return stripped


def _extract_json_span(text: str) -> str | None:
    """从任意文本中截取第一个最外层 JSON 对象/数组。"""
    for opener, closer in (("{", "}"), ("[", "]")):
        start = text.find(opener)
        if start == -1:
            continue
        depth = 0
        in_string = False
        escape = False
        for idx in range(start, len(text)):
            char = text[idx]
            if in_string:
                if escape:
                    escape = False
                elif char == "\\":
                    escape = True
                elif char == '"':
                    in_string = False
                continue
            if char == '"':
                in_string = True
            elif char == opener:
                depth += 1
            elif char == closer:
                depth -= 1
                if depth == 0:
                    return text[start : idx + 1]
    return None


def _repair_common_json_issues(text: str) -> str:
    """修补常见瑕疵：尾随逗号、中文引号、单引号、智能引号。"""
    repaired = text
    repaired = repaired.replace("“", '"').replace("”", '"').replace("‘", "'").replace("’", "'")
    # 去掉行内 // 注释（不处理字符串内部的，模型输出基本够用）
    repaired = re.sub(r"(?m)(^|\s)//[^\n]*$", "", repaired)
    # 去掉尾随逗号：,}  ,]
    repaired = re.sub(r",\s*([}\]])", r"\1", repaired)
    return repaired


def loads_json_relaxed(text: str) -> Any:
    """把大模型输出解析成 Python 对象，失败抛 LLMError。"""
    if not text or not text.strip():
        raise LLMError("模型输出为空，无法解析")

    candidates: list[str] = []
    stripped = _strip_fence(text)
    candidates.append(stripped)
    span = _extract_json_span(stripped)
    if span and span != stripped:
        candidates.append(span)

    for candidate in candidates:
        for attempt in (candidate, _repair_common_json_issues(candidate)):
            try:
                return json.loads(attempt)
            except json.JSONDecodeError:
                continue

    raise LLMError(f"无法解析模型输出的 JSON：{_truncate(text, 200)}")