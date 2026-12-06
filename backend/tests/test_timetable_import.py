"""课表时间补齐 + 展开导入的测试。

重点验证"不猜"：缺学期锚点、缺时间、缺星期时都要明确拒绝，
而不是塞一个默认值；以及同一份课表重复导入不会产生重复日程。
"""

from __future__ import annotations

from datetime import date

import pytest
from fastapi.testclient import TestClient

from app.main import app


def _rows() -> list[dict]:
    return [
        {
            "title": "操作系统",
            "weekday": 3,
            "weeks_text": "1-2周",
            "start_time": "10:00",
            "end_time": "11:40",
            "location": "文渊楼C座458",
            "teacher": "陈莉",
        }
    ]


def test_import_without_term_start_is_rejected() -> None:
    with TestClient(app) as client:
        client.put("/api/settings", json={"term_start_date": None})
        response = client.post("/api/timetable/import", json={"rows": _rows()})
    assert response.status_code == 400
    assert "第 1 周" in response.json()["detail"]


def test_import_expands_weeks_to_occurrences() -> None:
    with TestClient(app) as client:
        client.put("/api/settings", json={"term_start_date": "2026-09-07"})
        created = client.post("/api/timetable/import", json={"rows": _rows()})
        assert created.status_code == 200
        body = created.json()
        # 1-2 周、每周三 → 2 次
        assert body["occurrences"] == 2
        assert body["created"] == 2
        assert body["skipped"] == []

        # 第 1 周周三 = 09-09，第 2 周周三 = 09-16
        listing = client.get(
            "/api/schedules",
            params={"start": "2026-09-07 00:00", "end": "2026-09-30 00:00", "limit": 50},
        ).json()
        titles = [
            (item["title"], item["start_time"].replace("T", " ")[:16]) for item in listing["items"]
        ]
        assert ("操作系统", "2026-09-09 10:00") in titles
        assert ("操作系统", "2026-09-16 10:00") in titles

        # 再导一次：全部算重复，不会产生重复日程
        again = client.post("/api/timetable/import", json={"rows": _rows()}).json()
        assert again["created"] == 0
        assert again["duplicates"] == 2


def test_rows_without_time_are_skipped_with_reason() -> None:
    """时间是待确认的行必须被跳过，并说明原因。"""
    rows = _rows()
    rows[0].pop("start_time")
    rows[0].pop("end_time")
    with TestClient(app) as client:
        client.put("/api/settings", json={"term_start_date": "2026-09-07"})
        body = client.post("/api/timetable/import", json={"rows": rows}).json()
    assert body["created"] == 0
    assert body["skipped"][0]["title"] == "操作系统"
    assert "时间" in body["skipped"][0]["reason"]


def test_rows_without_location_are_skipped() -> None:
    """课程表必须带上课地点：没有教室的课次不能入库。"""
    for missing in ({}, {"location": "未排地点"}):
        rows = _rows()
        rows[0].pop("location")
        rows[0].update(missing)
        with TestClient(app) as client:
            client.put("/api/settings", json={"term_start_date": "2026-09-07"})
            body = client.post("/api/timetable/import", json={"rows": rows}).json()
        assert body["created"] == 0, missing
        assert "地点" in body["skipped"][0]["reason"], missing


def test_period_map_is_stored_and_used_for_parsing() -> None:
    """节次对照存进设置后，解析课表 PDF 会自动补时间。"""
    with TestClient(app) as client:
        saved = client.put(
            "/api/settings",
            json={"period_map": {"3-4": ["10:00", "11:40"], "1-2": ["08:00", "09:40"]}},
        )
        assert saved.status_code == 200
        assert saved.json()["period_map"]["3-4"] == ["10:00", "11:40"]

        from pathlib import Path

        pdf = Path(__file__).resolve().parent.parent.parent / "samples" / "timetable.pdf"
        if not pdf.exists():
            pytest.skip("样本 PDF 不存在（个人文件，可能已被清理）")
        with pdf.open("rb") as handle:
            parsed = client.post(
                "/api/extract/timetable",
                files={"file": ("timetable.pdf", handle, "application/pdf")},
            )
    assert parsed.status_code == 200
    rows = parsed.json()["rows"]
    assert rows, "应当解析出课程"
    filled = [row for row in rows if row["start_time"] and row["end_time"]]
    assert filled, "配置节次对照后应该有时间"
    for row in filled:
        assert row["start_time"] < row["end_time"]
    # 3-4 节课程必须是配置的 10:00-11:40
    three_four = [row for row in filled if row["period_start"] == 3 and row["period_end"] == 4]
    assert three_four and all(row["start_time"] == "10:00" for row in three_four)


def test_period_map_validation() -> None:
    with TestClient(app) as client:
        bad_order = client.put("/api/settings", json={"period_map": {"3-4": ["11:40", "10:00"]}})
        bad_key = client.put("/api/settings", json={"period_map": {"第三节": ["10:00", "11:40"]}})
        bad_clock = client.put("/api/settings", json={"period_map": {"3-4": ["25:00", "26:00"]}})
    assert bad_order.status_code == 422
    assert bad_key.status_code == 422
    assert bad_clock.status_code == 422