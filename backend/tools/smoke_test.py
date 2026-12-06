"""端到端冒烟测试：对运行中的服务走一遍完整业务流。

用法（服务已在 8000 端口运行）：
    python tools/smoke_test.py
"""

from __future__ import annotations

import sys
from pathlib import Path

import httpx

BASE = "http://127.0.0.1:8000"
ROOT = Path(__file__).resolve().parent.parent.parent
SAMPLE = ROOT / "samples" / "sample_notice.txt"


def main() -> int:
    client = httpx.Client(base_url=BASE, timeout=30)

    # 1. 健康检查 / 元信息
    health = client.get("/api/health").json()
    assert health["status"] == "ok", health
    meta = client.get("/api/meta").json()
    print(f"[1] 健康检查通过，类型 {len(meta['types'])} 种，大模型：{meta['llm_enabled']}")

    # 2. 清空现有数据，保证可重复运行
    for item in client.get("/api/schedules", params={"limit": 2000}).json()["items"]:
        client.delete(f"/api/schedules/{item['id']}")

    # 3. 粘贴文本提取（不上传文件）
    text = SAMPLE.read_text(encoding="utf-8")
    extraction = client.post(
        "/api/extract/text",
        json={"text": text, "default_date": "2025-11-17", "save": False},
    ).json()
    assert extraction["items"], "未提取到日程"
    print(f"[2] 文本提取 {len(extraction['items'])} 条，引擎={extraction['stats']['engine']}")

    # 4. 上传文件提取
    with SAMPLE.open("rb") as handle:
        uploaded = client.post(
            "/api/extract/file",
            files={"file": (SAMPLE.name, handle, "text/plain")},
            data={"default_date": "2025-11-17", "save": "false"},
        ).json()
    print(f"[3] 文件提取 {len(uploaded['items'])} 条，来源={SAMPLE.name}")

    # 5. 批量入库
    payload_items = [
        {
            key: item[key]
            for key in (
                "title",
                "type",
                "start_time",
                "end_time",
                "location",
                "notes",
                "remind_enabled",
                "remind_minutes",
                "extracted_by",
                "source_snippet",
            )
        }
        for item in extraction["items"]
    ]
    created = client.post("/api/schedules/bulk", json={"items": payload_items}).json()
    print(f"[4] 批量入库 {len(created)} 条")
    assert len(created) == len(payload_items)

    # 6. 列表 + 过滤
    listed = client.get("/api/schedules", params={"limit": 2000}).json()
    assert listed["total"] == len(created)
    courses = client.get("/api/schedules", params={"type": "course", "limit": 2000}).json()
    print(f"[5] 列表总数 {listed['total']}，其中课程 {courses['total']} 条")

    # 7. 更新（改提醒时长 + 拖拽改时间）
    target = created[0]
    updated = client.patch(
        f"/api/schedules/{target['id']}",
        json={"remind_minutes": 60, "remind_enabled": True},
    ).json()
    assert updated["remind_minutes"] == 60
    print(f"[6] 更新成功：{updated['title']} 提醒 {updated['remind_minutes']} 分钟")

    # 8. 非法 JSON 被拒绝（结束早于开始）
    bad = client.post(
        "/api/schedules/validate",
        json={"title": "错误示例", "type": "task", "start_time": "2025-11-20 10:00", "end_time": "2025-11-20 09:00"},
    ).json()
    assert bad["ok"] is False and bad["errors"]
    print(f"[7] JSON 校验正确拒绝：{bad['errors'][0]['msg']}")

    # 9. ICS 导出
    response = client.get("/api/schedules/export.ics")
    assert response.status_code == 200
    ics = response.content.decode("utf-8")
    assert ics.startswith("BEGIN:VCALENDAR") and ics.endswith("END:VCALENDAR\r\n")
    assert ics.count("BEGIN:VEVENT") == len(created)
    assert "BEGIN:VALARM" in ics
    out = ROOT / "samples" / "exported.ics"
    out.write_text(ics, encoding="utf-8", newline="")
    print(f"[8] ICS 导出成功：{len(ics)} 字节，{ics.count('BEGIN:VEVENT')} 个事件 → {out.name}")

    # 10. 前端静态资源
    index = client.get("/")
    assert index.status_code == 200 and "<div id=\"app\">" in index.text
    print("[9] 网页端 index.html 可访问")

    client.close()
    print("\n全部冒烟测试通过 ✅")
    return 0


if __name__ == "__main__":
    sys.exit(main())