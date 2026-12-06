"""应用配置。

所有配置均可通过环境变量或 backend/.env 文件覆盖（pydantic-settings 会自动读取）。
配置项命名规则：环境变量名 = 字段名的大写形式，例如 LLM_API_KEY / TZ_NAME。
"""

from __future__ import annotations

from functools import lru_cache
from pathlib import Path
from typing import List

from pydantic_settings import BaseSettings, SettingsConfigDict

# backend/ 目录，用于定位默认的数据库文件与 .env
BASE_DIR = Path(__file__).resolve().parent.parent


class Settings(BaseSettings):
    """全局配置对象（单例，见 get_settings）。"""

    model_config = SettingsConfigDict(
        env_file=str(BASE_DIR / ".env"),
        env_file_encoding="utf-8",
        extra="ignore",
    )

    # ------------------------- 基础服务 -------------------------
    app_name: str = "文本日程提取系统"
    app_version: str = "1.0.0"
    debug: bool = False
    # 数据库连接串，默认使用 backend/data/schedule.db 的 SQLite
    database_url: str = f"sqlite:///{(BASE_DIR / 'data' / 'schedule.db').as_posix()}"
    # 允许跨域的来源，逗号分隔；* 表示全部允许（局域网内手机 App 调试建议保留）
    cors_origins: str = "*"
    # 日程使用的本地时区（用于带时区的时间归一化与 ICS 导出）
    tz_name: str = "Asia/Shanghai"

    # ------------------------- 大模型 -------------------------
    # 兼容 OpenAI Chat Completions 协议的任意服务（DeepSeek / 通义 / Moonshot / vLLM / Ollama）
    llm_base_url: str = "https://api.deepseek.com/v1"
    llm_api_key: str = ""
    llm_model: str = "deepseek-chat"
    llm_timeout: float = 90.0
    llm_temperature: float = 0.1
    # 单次送给模型的最大字符数（超长会截断，避免 token 爆炸）
    llm_max_input_chars: int = 12000

    # ------------------------- 业务限制 -------------------------
    # 上传文件大小上限（字节），默认 8MB
    max_upload_bytes: int = 8 * 1024 * 1024
    # 提前提醒时长允许范围（分钟）：0 ~ 7 天
    max_remind_minutes: int = 7 * 24 * 60

    # ------------------------- 账号与权限 -------------------------
    # 首次启动时用于创建管理员；已存在管理员时这两项不再生效
    admin_username: str = "admin"
    # 留空则自动生成随机密码并打印到日志（只打印一次），避免"默认弱密码"上线
    admin_password: str = ""
    # 登录会话有效期（小时）
    auth_token_ttl_hours: int = 12
    # 连续输错密码达到该次数后暂时锁定（防爆破）
    auth_max_failures: int = 5
    # 锁定时长（秒）
    auth_lock_seconds: int = 300
    # 全局强制登录：开启后普通数据接口也要求带令牌（默认关闭，兼容空间码匿名用法）
    require_auth: bool = False

    @property
    def cors_origin_list(self) -> List[str]:
        """把逗号分隔的 CORS 配置解析成列表。"""
        origins = [o.strip() for o in self.cors_origins.split(",") if o.strip()]
        return origins or ["*"]

    @property
    def llm_enabled(self) -> bool:
        """是否配置了可用的大模型；未配置时系统自动降级为规则提取器。"""
        return bool(self.llm_api_key.strip())


@lru_cache
def get_settings() -> Settings:
    """缓存配置单例，避免重复解析 .env。"""
    return Settings()