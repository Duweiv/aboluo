"""把课表按指定参数导入日历（用于恢复被误删的数据）。

用法：
    python tools/restore_timetable.py --term-start 2026-09-07 --pdf samples/timetable.pdf

与 check_timetable_import.py 的区别：**只导入，不删除任何东西**。
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[2]

# 与删除时的配置保持一致，才能把数据还原成原来的样子
DEFAULT_MAP = {
    "1-2": ["08:00", "09:40"],
    "3-4": ["10:00", "11:40"],
    "5-6": ["14:00", "15:40"],
    "7-8": ["16:00", "17:40"],
    "9-10": ["19:00", "20:40"],
    "11-12": ["20:50", "22:30"],
}


def main() -> int:
    parser = argparse.ArgumentParser(description="按指定学期锚点与节次对照导入课表")
    parser.add_argument("--term-start", required=True, help="第 1 周周一，YYYY-MM-DD")
    parser.add_argument("--pdf", default=str(ROOT / "samples" / "timetable.pdf"))
    parser.add_argument("--base", default="http://127.0.0.1:8000")
    args = parser.parse_args()

    pdf = Path(args.pdf)
    if not pdf.exists():
        print(f"找不到 PDF：{pdf}")
        return 1

    with httpx.Client(timeout=120, base_url=args.base) as client:
        client.put(
            "/api/settings",
            json={"term_start_date": args.term_start, "period_map": DEFAULT_MAP},
        ).raise_for_status()

        with pdf.open("rb") as handle:
            parsed = client.post(
                "/api/extract/timetable",
                files={"file": (pdf.name, handle, "application/pdf")},
            )
        parsed.raise_for_status()
        rows = parsed.json()["rows"]

        payload_rows = [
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
            for row in rows
            if row["weekday"] and row["week_start"] is not None
        ]
        outcome = client.post(
            "/api/timetable/import",
            json={"rows": payload_rows, "source_filename": pdf.name},
        )
        outcome.raise_for_status()
        data = outcome.json()
        total = client.get("/api/schedules", params={"limit": 2000}).json()["total"]

    print(f"写入 {data['created']} 条，重复跳过 {data['duplicates']} 条，展开 {data['occurrences']} 次")
    for item in data["skipped"]:
        print(f"  未导入 {item['title']}：{item['reason']}")
    print(f"当前日程总数：{total}")
    return 0


if __name__ == "__main__":
    sys.exit(main())