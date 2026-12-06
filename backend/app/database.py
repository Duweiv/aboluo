"""数据库初始化（SQLAlchemy 2.0 + SQLite）。

本项目是单用户/小团队场景，使用 SQLite 足够；若需换 PostgreSQL，
只需修改环境变量 DATABASE_URL，ORM 层无需改动。
"""

from __future__ import annotations

from pathlib import Path

from sqlalchemy import create_engine, event
from sqlalchemy.orm import DeclarativeBase, sessionmaker

from .config import get_settings

settings = get_settings()


def _ensure_sqlite_dir(url: str) -> None:
    """SQLite 文件所在目录不存在时自动创建，避免启动即报错。"""
    prefix = "sqlite:///"
    if url.startswith(prefix):
        db_path = Path(url[len(prefix):])
        db_path.parent.mkdir(parents=True, exist_ok=True)


_ensure_sqlite_dir(settings.database_url)

# check_same_thread=False：FastAPI 的线程池中复用连接需要放开该限制
engine = create_engine(
    settings.database_url,
    connect_args={"check_same_thread": False} if settings.database_url.startswith("sqlite") else {},
    pool_pre_ping=True,
    future=True,
)


@event.listens_for(engine, "connect")
def _sqlite_pragma(dbapi_connection, _connection_record):  # pragma: no cover - 引擎回调
    """开启外键约束与 WAL 日志，提升并发读写体验。"""
    if not settings.database_url.startswith("sqlite"):
        return
    cursor = dbapi_connection.cursor()
    cursor.execute("PRAGMA foreign_keys=ON")
    cursor.execute("PRAGMA journal_mode=WAL")
    cursor.close()


SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False, expire_on_commit=False)


class Base(DeclarativeBase):
    """所有 ORM 模型的基类。"""


def get_db():
    """FastAPI 依赖：每个请求一个数据库会话，请求结束后自动关闭。"""
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()


def _columns(conn, table: str) -> set[str]:
    """读取表的现有列名（用于判定是否需要迁移）。"""
    rows = conn.exec_driver_sql(f"PRAGMA table_info({table})").fetchall()
    return {row[1] for row in rows}


def _migrate(conn) -> None:
    """就地升级老库：补 owner_key 列、重建 app_settings 的复合主键。

    只对 SQLite 生效；create_all 不会修改已存在的表，所以老数据必须走这里。
    已存在的日程会被打上 default 空间码，不会丢。
    """
    if not settings.database_url.startswith("sqlite"):
        return

    # 1) schedules 增加 owner_key（老数据归 default）
    columns = _columns(conn, "schedules")
    if columns and "owner_key" not in columns:
        conn.exec_driver_sql(
            "ALTER TABLE schedules ADD COLUMN owner_key VARCHAR(64) NOT NULL DEFAULT 'default'"
        )
        conn.exec_driver_sql("CREATE INDEX IF NOT EXISTS ix_schedules_owner_key ON schedules (owner_key)")

    # 2) app_settings 主键从 key 变成 (owner_key, key)：SQLite 只能重建表
    columns = _columns(conn, "app_settings")
    if columns and "owner_key" not in columns:
        conn.exec_driver_sql("ALTER TABLE app_settings RENAME TO app_settings_legacy")
        conn.exec_driver_sql(
            "CREATE TABLE app_settings ("
            " owner_key VARCHAR(64) NOT NULL DEFAULT 'default',"
            " key VARCHAR(64) NOT NULL,"
            " value TEXT,"
            " updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,"
            " PRIMARY KEY (owner_key, key)"
            ")"
        )
        conn.exec_driver_sql(
            "INSERT INTO app_settings (owner_key, key, value, updated_at)"
            " SELECT 'default', key, value, updated_at FROM app_settings_legacy"
        )
        conn.exec_driver_sql("DROP TABLE app_settings_legacy")


def init_db() -> None:
    """创建所有数据表（幂等，可重复调用），并补齐老库缺失的列。"""
    from . import models  # noqa: F401  确保模型已注册到 Base.metadata

    Base.metadata.create_all(bind=engine)
    with engine.begin() as conn:
        _migrate(conn)