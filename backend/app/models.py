"""ORM 模型定义。

日程（Schedule）是本系统唯一的核心实体，使用单一表存储：
    标题 / 类型 / 起止时间 / 地点 / 备注 / 提醒开关 / 提前提醒时长 / 来源信息
"""

from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import Boolean, DateTime, ForeignKey, Integer, String, Text, func
from sqlalchemy.orm import Mapped, mapped_column

from .database import Base


def _utcnow() -> datetime:
    """统一使用不带时区的 UTC 时间，避免 SQLite 存储时区带来的歧义。"""
    return datetime.now(timezone.utc).replace(tzinfo=None)


class Schedule(Base):
    """一条日程。

    时间字段约定：
    * start_time / end_time 存的是"用户本地时间"（默认 Asia/Shanghai）的朴素 datetime；
    * created_at / updated_at 存 UTC，仅用于审计，不参与业务判断。
    """

    __tablename__ = "schedules"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)

    # 空间码：同一台服务器上多个使用者靠它隔离数据（浏览器 localStorage 里的随机码）
    owner_key: Mapped[str] = mapped_column(
        String(64), nullable=False, default="default", index=True, comment="空间码（数据归属）"
    )

    title: Mapped[str] = mapped_column(String(200), nullable=False, comment="日程标题")
    # 取值见 schemas.ScheduleType：course/homework/task/exam/activity/other
    type: Mapped[str] = mapped_column(String(20), nullable=False, default="task", index=True)

    start_time: Mapped[datetime] = mapped_column(DateTime, nullable=False, index=True, comment="开始时间（本地时间）")
    end_time: Mapped[datetime] = mapped_column(DateTime, nullable=False, comment="结束时间（本地时间）")

    location: Mapped[str | None] = mapped_column(String(200), nullable=True, comment="地点")
    notes: Mapped[str | None] = mapped_column(Text, nullable=True, comment="备注")

    remind_enabled: Mapped[bool] = mapped_column(Boolean, nullable=False, default=True, comment="是否开启提醒")
    remind_minutes: Mapped[int] = mapped_column(
        Integer, nullable=False, default=30, comment="提前提醒时长（分钟）"
    )

    # ------------------------- 溯源信息 -------------------------
    # 提取自哪段原文（截断保存，便于用户回溯），以及来源文件名
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True, comment="提取来源文本片段")
    source_filename: Mapped[str | None] = mapped_column(String(255), nullable=True, comment="来源文件名")
    # 提取方式：llm / heuristic / manual
    extracted_by: Mapped[str] = mapped_column(String(20), nullable=False, default="manual")

    created_at: Mapped[datetime] = mapped_column(DateTime, nullable=False, default=_utcnow, server_default=func.now())
    updated_at: Mapped[datetime] = mapped_column(
        DateTime, nullable=False, default=_utcnow, onupdate=_utcnow, server_default=func.now()
    )

    def __repr__(self) -> str:  # pragma: no cover - 调试辅助
        return f"<Schedule id={self.id} title={self.title!r} start={self.start_time:%Y-%m-%d %H:%M}>"


class AppSetting(Base):
    """键值型应用配置（按空间码隔离）。

    目前只用它存"第 1 周起始日期""节次时间对照"这类参数：周次换算公历日期必须有锚点，
    而锚点属于用户输入（规则③：信息缺失要标待确认，不能猜），所以必须可配置。
    多人共用一个后端时，这些参数也必须各存各的，故主键是 (owner_key, key)。
    """

    __tablename__ = "app_settings"

    owner_key: Mapped[str] = mapped_column(String(64), primary_key=True, default="default")
    key: Mapped[str] = mapped_column(String(64), primary_key=True)
    value: Mapped[str | None] = mapped_column(Text, nullable=True, comment="字符串形式的值，空表示未设置")
    updated_at: Mapped[datetime] = mapped_column(
        DateTime, nullable=False, default=_utcnow, onupdate=_utcnow, server_default=func.now()
    )


class User(Base):
    """账号。

    角色只有两种：
    * ``admin``：可访问 ``/api/admin/*`` 下的管理接口；
    * ``user``：只能用日程相关接口（登录成功后同样进不了管理接口）。

    每个账号自带一个 ``owner_key``（空间码），登录后服务端按它划数据范围——
    这样客户端即使伪造 ``X-Owner-Key`` 也拿不到别人的数据。
    """

    __tablename__ = "users"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    username: Mapped[str] = mapped_column(String(64), nullable=False, unique=True, index=True)
    password_hash: Mapped[str] = mapped_column(String(255), nullable=False, comment="PBKDF2-SHA256 加盐哈希")
    role: Mapped[str] = mapped_column(String(16), nullable=False, default="user", index=True)

    # 账号禁用后：令牌立即失效，且无法再登录
    disabled: Mapped[bool] = mapped_column(Boolean, nullable=False, default=False)

    # 该账号的日程归属；与匿名空间码同构，便于沿用现有按 owner_key 过滤的全部查询
    owner_key: Mapped[str] = mapped_column(String(64), nullable=False, unique=True, index=True)

    created_at: Mapped[datetime] = mapped_column(DateTime, nullable=False, default=_utcnow, server_default=func.now())
    last_login_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)

    # 连续登录失败次数与锁定截止时间（防爆破，进程内存级也够用，这里落库便于多进程一致）
    failed_attempts: Mapped[int] = mapped_column(Integer, nullable=False, default=0)
    locked_until: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)

    def __repr__(self) -> str:  # pragma: no cover - 调试辅助
        return f"<User id={self.id} username={self.username!r} role={self.role}>"


class AuthSession(Base):
    """登录会话。

    只存令牌的 SHA-256 摘要：即使数据库泄露也拿不到可直接使用的令牌。
    """

    __tablename__ = "auth_sessions"

    id: Mapped[int] = mapped_column(Integer, primary_key=True, autoincrement=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    token_hash: Mapped[str] = mapped_column(String(64), nullable=False, unique=True, index=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime, nullable=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, nullable=False, default=_utcnow, server_default=func.now())