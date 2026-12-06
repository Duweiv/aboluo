"""端到端接口测试（TestClient + SQLite 临时库）。

覆盖：元信息、JSON 校验、CRUD、文本/文件提取、批量入库、ICS 导出。
大模型未配置，因此提取走规则引擎分支（离线可复现）。
"""

from __future__ import annotations

import io
from datetime import date

import pytest
from docx import Document
from pypdf import PdfWriter

VALID = {
    "title": "高等数学",
    "type": "course",
    "start_time": "2025-11-17 10:00",
    "end_time": "2025-11-17 11:40",
    "location": "教学楼A301",
    "notes": "第3-4节",
    "remind_enabled": True,
    "remind_minutes": 15,
}


# ---------------------------------------------------------------------- #
# 元信息 / 健康检查
# ---------------------------------------------------------------------- #
def test_health(client):
    response = client.get("/api/health")
    assert response.status_code == 200
    payload = response.json()
    assert payload["status"] == "ok"
    assert payload["llm_enabled"] is False


def test_meta_lists_types(client):
    payload = client.get("/api/meta").json()
    assert len(payload["types"]) == 6
    assert {t["value"] for t in payload["types"]} == {"course", "homework", "task", "exam", "activity", "other"}
    assert payload["max_upload_bytes"] > 0


def test_schema_endpoint(client):
    schema = client.get("/api/schema/schedule").json()
    assert schema["title"] == "ScheduleCreate"
    assert "start_time" in schema["properties"]
    assert "end_time" in schema["properties"]
    assert schema.get("additionalProperties") is False


# ---------------------------------------------------------------------- #
# JSON 校验
# ---------------------------------------------------------------------- #
def test_validate_ok(client):
    response = client.post("/api/schedules/validate", json=VALID)
    assert response.status_code == 200
    payload = response.json()
    assert payload["ok"] is True
    assert payload["normalized"]["type"] == "course"
    assert payload["normalized"]["duration_minutes"] == 100


@pytest.mark.parametrize(
    "mutate,expected_field",
    [
        (lambda d: d.pop("end_time"), "end_time"),
        (lambda d: d.update(end_time="2025-11-17 09:00"), ""),
        (lambda d: d.update(type="unknown"), "type"),
        (lambda d: d.update(remind_minutes=999999), "remind_minutes"),
        (lambda d: d.update(unexpected="x"), "unexpected"),
        (lambda d: d.update(title="  "), "title"),
    ],
)
def test_validate_reports_errors(client, mutate, expected_field):
    payload = dict(VALID)
    mutate(payload)
    response = client.post("/api/schedules/validate", json=payload)
    body = response.json()
    assert body["ok"] is False
    assert body["errors"]
    if expected_field:
        assert any(expected_field in err["loc"] for err in body["errors"])


def test_create_invalid_returns_422(client):
    payload = {**VALID, "end_time": "2025-11-17 09:00"}
    response = client.post("/api/schedules", json=payload)
    assert response.status_code == 422
    body = response.json()
    assert body["detail"] == "请求数据校验失败"
    assert body["errors"]


# ---------------------------------------------------------------------- #
# CRUD
# ---------------------------------------------------------------------- #
def test_create_and_get(client):
    created = client.post("/api/schedules", json=VALID)
    assert created.status_code == 201
    body = created.json()
    schedule_id = body["id"]
    assert body["type_label"] == "课程"
    assert body["remind_at"] == "2025-11-17T09:45:00"

    fetched = client.get(f"/api/schedules/{schedule_id}")
    assert fetched.status_code == 200
    assert fetched.json()["title"] == "高等数学"


def test_get_missing_returns_404(client):
    assert client.get("/api/schedules/99999").status_code == 404


def test_list_filters(client):
    client.post("/api/schedules", json=VALID)
    client.post(
        "/api/schedules",
        json={**VALID, "title": "操作系统作业", "type": "homework", "start_time": "2025-11-20 20:00", "end_time": "2025-11-20 21:00"},
    )

    all_items = client.get("/api/schedules").json()
    assert all_items["total"] == 2

    by_type = client.get("/api/schedules", params={"type": "homework"}).json()
    assert by_type["total"] == 1
    assert by_type["items"][0]["title"] == "操作系统作业"

    by_range = client.get("/api/schedules", params={"start": "2025-11-18T00:00:00", "end": "2025-11-21T00:00:00"}).json()
    assert by_range["total"] == 1

    by_keyword = client.get("/api/schedules", params={"keyword": "数学"}).json()
    assert by_keyword["total"] == 1


def test_list_with_timezone_aware_range(client):
    """前端传来带 +08:00 的时间时，必须按本地时间正确比较（回归测试）。"""
    client.post(
        "/api/schedules",
        json={**VALID, "title": "周会", "type": "activity", "start_time": "2025-11-20 20:00", "end_time": "2025-11-20 21:00"},
    )
    response = client.get(
        "/api/schedules",
        params={"start": "2025-11-18T00:00:00+08:00", "end": "2025-11-21T00:00:00+08:00"},
    )
    assert response.json()["total"] == 1

    # UTC 写法同样要能命中（2025-11-20T12:00Z = 本地 20:00）
    response = client.get(
        "/api/schedules",
        params={"start": "2025-11-20T12:00:00Z", "end": "2025-11-20T13:30:00Z"},
    )
    assert response.json()["total"] == 1


def test_update_partial(client):
    schedule_id = client.post("/api/schedules", json=VALID).json()["id"]
    response = client.patch(f"/api/schedules/{schedule_id}", json={"remind_minutes": 60, "location": "线上"})
    assert response.status_code == 200
    body = response.json()
    assert body["remind_minutes"] == 60
    assert body["location"] == "线上"
    assert body["title"] == "高等数学"  # 未提交字段保持不变


def test_update_rejects_invalid_time_range(client):
    schedule_id = client.post("/api/schedules", json=VALID).json()["id"]
    response = client.patch(f"/api/schedules/{schedule_id}", json={"start_time": "2025-11-17 12:00"})
    assert response.status_code == 422  # 12:00 开始会晚于原结束时间 11:40


def test_replace_put(client):
    schedule_id = client.post("/api/schedules", json=VALID).json()["id"]
    response = client.put(f"/api/schedules/{schedule_id}", json={**VALID, "title": "线性代数", "type": "course"})
    assert response.status_code == 200
    assert response.json()["title"] == "线性代数"


def test_delete(client):
    schedule_id = client.post("/api/schedules", json=VALID).json()["id"]
    assert client.delete(f"/api/schedules/{schedule_id}").status_code == 204
    assert client.get(f"/api/schedules/{schedule_id}").status_code == 404


def test_bulk_create_and_delete(client):
    items = [
        {**VALID, "title": "课程A", "start_time": "2025-11-17 08:00", "end_time": "2025-11-17 09:00"},
        {**VALID, "title": "课程B", "start_time": "2025-11-18 08:00", "end_time": "2025-11-18 09:00"},
    ]
    created = client.post("/api/schedules/bulk", json={"items": items})
    assert created.status_code == 201
    ids = [item["id"] for item in created.json()]
    assert len(ids) == 2

    deleted = client.post("/api/schedules/bulk-delete", json={"ids": ids})
    assert deleted.json()["deleted"] == 2
    assert client.get("/api/schedules").json()["total"] == 0


def test_bulk_rejects_empty(client):
    assert client.post("/api/schedules/bulk", json={"items": []}).status_code == 422


# ---------------------------------------------------------------------- #
# 提取
# ---------------------------------------------------------------------- #
SAMPLE_TEXT = """【课程安排】
高等数学A 周一 第3-4节 教学楼A301
大学英语 周二 第1-2节 外语楼B204

【作业】
操作系统作业3 截止 11月20日 23:59，提交到学习通。
"""


def test_extract_text_heuristic(client):
    response = client.post(
        "/api/extract/text",
        json={"text": SAMPLE_TEXT, "default_date": "2025-11-17"},
    )
    assert response.status_code == 200
    body = response.json()
    assert body["stats"]["engine"] == "heuristic"
    assert len(body["items"]) == 3
    titles = [item["title"] for item in body["items"]]
    assert any("高等数学" in t for t in titles)
    assert any("操作系统作业" in t for t in titles)
    # 默认不入库
    assert body["saved"] == []
    assert client.get("/api/schedules").json()["total"] == 0


def test_extract_text_with_save(client):
    response = client.post(
        "/api/extract/text",
        json={"text": SAMPLE_TEXT, "default_date": "2025-11-17", "save": True},
    )
    body = response.json()
    assert len(body["saved"]) == len(body["items"])
    assert client.get("/api/schedules").json()["total"] == len(body["items"])


def test_extract_text_empty_rejected(client):
    assert client.post("/api/extract/text", json={"text": ""}).status_code == 422


def test_extract_text_bad_default_date(client):
    response = client.post("/api/extract/text", json={"text": "明天 8:00 上课", "default_date": "2025/11/17"})
    assert response.status_code == 400


def test_extract_upload_txt(client):
    response = client.post(
        "/api/extract/file",
        files={"file": ("notice.txt", SAMPLE_TEXT.encode("utf-8"), "text/plain")},
        data={"default_date": "2025-11-17"},
    )
    assert response.status_code == 200
    assert len(response.json()["items"]) == 3


def test_extract_upload_docx(client):
    document = Document()
    document.add_paragraph("小组会议 2025-11-19 14:00-15:00 在图书馆讨论")
    document.add_paragraph("数据结构实验报告 截止 11月22日 18:00")
    buffer = io.BytesIO()
    document.save(buffer)

    response = client.post(
        "/api/extract/file",
        files={
            "file": (
                "notice.docx",
                buffer.getvalue(),
                "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            )
        },
        data={"default_date": "2025-11-17"},
    )
    assert response.status_code == 200
    body = response.json()
    assert len(body["items"]) >= 2
    assert any("会议" in item["title"] for item in body["items"])


def test_extract_upload_pdf_without_text_layer(client):
    writer = PdfWriter()
    writer.add_blank_page(width=595, height=842)
    buffer = io.BytesIO()
    writer.write(buffer)

    response = client.post(
        "/api/extract/file",
        files={"file": ("scan.pdf", buffer.getvalue(), "application/pdf")},
    )
    assert response.status_code == 422
    assert response.json()["detail"]["code"] == "pdf_no_text_layer"


def test_extract_upload_unsupported_type(client):
    response = client.post("/api/extract/file", files={"file": ("a.png", b"\x89PNG", "image/png")})
    assert response.status_code == 415
    assert response.json()["detail"]["code"] == "unsupported_type"


def test_extract_upload_gbk_txt(client):
    """GBK 编码的 txt 也要能正确解码（国内 Windows 常见）。"""
    response = client.post(
        "/api/extract/file",
        files={"file": ("gbk.txt", SAMPLE_TEXT.encode("gbk"), "text/plain")},
        data={"default_date": "2025-11-17"},
    )
    assert response.status_code == 200
    assert len(response.json()["items"]) == 3


# ---------------------------------------------------------------------- #
# ICS 导出
# ---------------------------------------------------------------------- #
def test_export_ics(client):
    client.post("/api/schedules", json=VALID)
    response = client.get("/api/schedules/export.ics")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/calendar")
    assert "attachment" in response.headers["content-disposition"]

    body = response.content.decode("utf-8")
    assert body.startswith("BEGIN:VCALENDAR")
    assert "DTSTART:20251117T100000" in body
    assert "SUMMARY:高等数学" in body
    assert "BEGIN:VALARM" in body
    assert "TRIGGER:-PT15M" in body
    assert body.endswith("END:VCALENDAR\r\n")


def test_export_ics_alias_and_filters(client):
    client.post("/api/schedules", json=VALID)
    client.post(
        "/api/schedules",
        json={**VALID, "title": "作业", "type": "homework", "start_time": "2025-11-20 20:00", "end_time": "2025-11-20 21:00"},
    )
    body = client.get("/api/export/ics", params={"types": "homework"}).content.decode("utf-8")
    assert "SUMMARY:作业" in body
    assert "SUMMARY:高等数学" not in body


def test_export_empty_calendar(client):
    response = client.get("/api/schedules/export.ics")
    assert response.status_code == 200
    body = response.content.decode("utf-8")
    assert "BEGIN:VEVENT" not in body
    assert "END:VCALENDAR" in body


def test_export_route_not_shadowed_by_detail_route(client):
    """/api/schedules/export.ics 不能被 /api/schedules/{id} 抢走。"""
    assert client.get("/api/schedules/export.ics").status_code == 200