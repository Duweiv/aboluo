"""空间码隔离：多人共用一个后端时，彼此不能看/改/删对方的日程与设置。

约定：请求头 ``X-Owner-Key`` 决定数据归属；不带头落到 ``default``（兼容老客户端）。
"""

from __future__ import annotations

from fastapi.testclient import TestClient

from app.main import app

ALICE = {"X-Owner-Key": "alice-space-001"}
BOB = {"X-Owner-Key": "bob-space-002"}

PAYLOAD = {
    "title": "操作系统",
    "type": "course",
    "start_time": "2026-09-07T10:00:00",
    "end_time": "2026-09-07T11:40:00",
    "location": "文宗楼1-106",
}


def _create(client: TestClient, headers: dict[str, str], title: str = "操作系统") -> int:
    resp = client.post("/api/schedules", json={**PAYLOAD, "title": title}, headers=headers)
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def test_spaces_do_not_see_each_other() -> None:
    with TestClient(app) as client:
        _create(client, ALICE)
        assert client.get("/api/schedules", headers=ALICE).json()["total"] == 1
        # 换个空间码：看不到 alice 的日程
        assert client.get("/api/schedules", headers=BOB).json()["total"] == 0
        # 不带空间码 = default 空间，同样看不到
        assert client.get("/api/schedules").json()["total"] == 0


def test_cannot_read_or_modify_other_space_schedule() -> None:
    with TestClient(app) as client:
        schedule_id = _create(client, ALICE)

        # 别人的 id 一律当不存在，避免越权读取
        assert client.get(f"/api/schedules/{schedule_id}", headers=BOB).status_code == 404
        assert (
            client.patch(f"/api/schedules/{schedule_id}", json={"title": "改掉"}, headers=BOB).status_code
            == 404
        )
        assert client.delete(f"/api/schedules/{schedule_id}", headers=BOB).status_code == 404

        # 批量删除也不能删别人的
        deleted = client.post("/api/schedules/bulk-delete", json={"ids": [schedule_id]}, headers=BOB).json()
        assert deleted["deleted"] == 0

        # alice 自己的还在
        assert client.get(f"/api/schedules/{schedule_id}", headers=ALICE).status_code == 200


def test_bulk_create_writes_into_caller_space() -> None:
    with TestClient(app) as client:
        resp = client.post("/api/schedules/bulk", json={"items": [PAYLOAD, {**PAYLOAD, "title": "离散数学"}]}, headers=BOB)
        assert resp.status_code == 201
        assert client.get("/api/schedules", headers=BOB).json()["total"] == 2
        assert client.get("/api/schedules", headers=ALICE).json()["total"] == 0


def test_settings_are_per_space() -> None:
    """学期锚点、节次对照也必须各存各的。"""
    with TestClient(app) as client:
        client.put(
            "/api/settings",
            json={"term_start_date": "2026-09-07", "period_map": {"3-4": ["10:00", "11:40"]}},
            headers=ALICE,
        )
        alice = client.get("/api/settings", headers=ALICE).json()
        bob = client.get("/api/settings", headers=BOB).json()
        assert alice["term_start_date"] == "2026-09-07"
        assert alice["period_map"] == {"3-4": ["10:00", "11:40"]}
        assert bob["term_start_date"] is None
        assert bob["period_map"] == {}


def test_export_only_contains_own_space() -> None:
    with TestClient(app) as client:
        _create(client, ALICE, title="ALICE-ONLY")
        alice_ics = client.get("/api/schedules/export.ics", headers=ALICE).text
        bob_ics = client.get("/api/schedules/export.ics", headers=BOB).text
        assert "ALICE-ONLY" in alice_ics
        assert "ALICE-ONLY" not in bob_ics


def test_invalid_owner_key_rejected() -> None:
    with TestClient(app) as client:
        # 空格、超长都不合法：宁可 400，也不静默写进奇怪的归属
        # （HTTP 头本身只能是 latin-1，中文根本发不出去，所以不在测试范围内）
        for bad in ("a b", "x" * 65):
            resp = client.get("/api/schedules", headers={"X-Owner-Key": bad})
            assert resp.status_code == 400, bad