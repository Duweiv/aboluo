"""端到端验证：填节次对照 → 解析课表 PDF 自动补时间 → 展开导入日历 → 清理。

只验证链路是否打通，用的时间是我编的示例作息；跑完会把测试数据与配置清掉。
"""

from __future__ import annotations

import sys
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[2]  # backend/tools/ → 仓库根目录
PDF = ROOT / "samples" / "timetable.pdf"
BASE = "http://127.0.0.1:8000"

# 示例作息（仅用于验证链路，不是任何学校的真实作息）
PERIOD_MAP = {
    "1-2": ["08:00", "09:40"],
    "3-4": ["10:00", "11:40"],
    "5-6": ["14:00", "15:40"],
    "7-8": ["16:00", "17:40"],
    "9-10": ["19:00", "20:40"],
    "11-12": ["20:50", "22:30"],
}


def main() -> int:
    with httpx.Client(timeout=60, base_url=BASE) as client:
        before_ids = {
            item["id"]
            for item in client.get("/api/schedules", params={"limit": 2000}).json()["items"]
        }
        before = len(before_ids)
        print(f"导入前日程总数：{before}")

        # 1. 配置学期锚点 + 节次对照
        saved = client.put(
            "/api/settings",
            json={"term_start_date": "2026-09-07", "period_map": PERIOD_MAP},
        )
        print("设置保存:", saved.status_code, "节次条目:", len(saved.json()["period_map"]))

        # 2. 解析课表 PDF（后端自动用设置里的对照表补时间）
        with PDF.open("rb") as handle:
            parsed = client.post(
                "/api/extract/timetable",
                files={"file": ("timetable.pdf", handle, "application/pdf")},
            )
        rows = parsed.json()["rows"]
        filled = [row for row in rows if row["start_time"]]
        print(f"解析 {len(rows)} 门课，其中 {len(filled)} 门已自动补出时间")
        for row in filled[:3]:
            print(
                f"   {row['weekday_label']} {row['period_label']} {row['title']} "
                f"{row['start_time']}-{row['end_time']} {row['location']}"
            )

        # 3. 展开导入：只取有星期/周次/时间的行
        ready = [
            {
                "title": row["title"],
                "weekday": row["weekday"],
                "weeks_text": row["weeks_text"],
                "week_start": row["week_start"],
                "week_end": row["week_end"],
                "week_parity": row["week_parity"],
                "start_time": row["start_time"],
                "end_time": row["end_time"],
                "location": row["location"],
                "teacher": row["teacher"],
                "teaching_class": row["teaching_class"],
            }
            for row in filled
            if row["weekday"] and row["week_start"] is not None
        ]
        outcome = client.post(
            "/api/timetable/import",
            json={"rows": ready, "source_filename": "timetable.pdf"},
        ).json()
        print(
            f"导入结果：写入 {outcome['created']} 条 / 重复 {outcome['duplicates']} / "
            f"成功课次 {outcome['occurrences']} / 跳过 {len(outcome['skipped'])}"
        )
        for item in outcome["skipped"]:
            print(f"   跳过 {item['title']}：{item['reason']}")

        # 4. 抽查一条展开后的日程
        sample = client.get(
            "/api/schedules",
            params={"start": "2026-09-07 00:00", "end": "2026-09-14 00:00", "limit": 50},
        ).json()["items"]
        for item in sample[:3]:
            print(f"   {item['start_time']} - {item['end_time']}  {item['title']}  {item['location']}")

        # 5. 清理：只删除本次运行写入的 id（绝不按来源标记批量删，避免误删用户数据）
        created_ids = [
            item["id"]
            for item in client.get("/api/schedules", params={"limit": 2000}).json()["items"]
            if item["id"] not in before_ids
        ]
        deleted = client.post("/api/schedules/bulk-delete", json={"ids": created_ids}).json()
        client.put("/api/settings", json={"term_start_date": None, "period_map": {}})
        after = client.get("/api/schedules", params={"limit": 2000}).json()["total"]
        print(f"清理：删除 {deleted['deleted']} 条本次写入的数据，总数回到 {after}")
        print("设置已重置:", client.get("/api/settings").json())
        return 0 if after == before else 1


if __name__ == "__main__":
    sys.exit(main())