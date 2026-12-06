"""应用配置接口测试：第 1 周起始日期的读写与"未配置"语义。"""

from __future__ import annotations

from fastapi.testclient import TestClient

from app.main import app


def test_term_start_defaults_to_unset() -> None:
    """默认未配置：必须返回 null，前端据此显示【待确认】。"""
    with TestClient(app) as client:
        response = client.get("/api/settings")
    assert response.status_code == 200
    body = response.json()
    assert body["term_start_date"] is None
    assert body["term_start_configured"] is False


def test_set_and_clear_term_start() -> None:
    with TestClient(app) as client:
        updated = client.put("/api/settings", json={"term_start_date": "2026-03-02"})
        assert updated.status_code == 200
        assert updated.json()["term_start_date"] == "2026-03-02"

        # meta 同步暴露，前端启动即可判断是否需要提示用户配置
        meta = client.get("/api/meta").json()
        assert meta["term_start_date"] == "2026-03-02"

        cleared = client.put("/api/settings", json={"term_start_date": None})
        assert cleared.status_code == 200
        assert cleared.json()["term_start_date"] is None


def test_partial_update_keeps_value() -> None:
    """请求体里不出现 term_start_date 时不应清空已有配置。"""
    with TestClient(app) as client:
        client.put("/api/settings", json={"term_start_date": "2026-09-07"})
        client.put("/api/settings", json={})
        assert client.get("/api/settings").json()["term_start_date"] == "2026-09-07"


def test_invalid_date_rejected() -> None:
    with TestClient(app) as client:
        response = client.put("/api/settings", json={"term_start_date": "2026-13-45"})
    assert response.status_code == 422