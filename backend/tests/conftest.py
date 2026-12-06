"""pytest 公共夹具。

关键点：
1. 在 import app 之前设置环境变量，让 Settings 指向临时数据库；
2. 显式关闭大模型（LLM_API_KEY 为空），走规则提取分支，保证离线可重复；
3. 临时目录用 mode=0o777 创建（本机沙箱下 0o700 目录会立刻不可访问）。
"""

from __future__ import annotations

import os
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

_TMP_ROOT = ROOT / ".pytest-tmp"
_TMP_ROOT.mkdir(mode=0o777, exist_ok=True)
_RUN_DIR = _TMP_ROOT / f"run-{os.getpid()}-{int(time.time())}"
_RUN_DIR.mkdir(mode=0o777, exist_ok=True)

os.environ["DATABASE_URL"] = f"sqlite:///{(_RUN_DIR / 'test.db').as_posix()}"
os.environ["LLM_API_KEY"] = ""
os.environ["CORS_ORIGINS"] = "*"

import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.database import SessionLocal, init_db  # noqa: E402
from app.main import app  # noqa: E402
from app.models import Schedule  # noqa: E402


@pytest.fixture(scope="session", autouse=True)
def _prepare_database():
    """整个测试会话开始前建表。"""
    init_db()
    yield


@pytest.fixture()
def client():
    """带 lifespan 的 TestClient（会再次触发 init_db，幂等）。"""
    with TestClient(app) as test_client:
        yield test_client


@pytest.fixture(autouse=True)
def _clean_schedules():
    """每个用例前清空日程表，保证用例之间互不影响。"""
    with SessionLocal() as session:
        session.query(Schedule).delete()
        session.commit()
    yield