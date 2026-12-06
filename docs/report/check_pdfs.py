"""成品 PDF 的结构核对：页数、横排插图页、目录、关键内容。"""

from __future__ import annotations

import re
import unicodedata
from pathlib import Path

from pypdf import PdfReader

DIST = Path(__file__).resolve().parent / "dist"


def norm(text: str | None) -> str:
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", text or ""))


def main() -> int:
    files = sorted(DIST.glob("*.pdf"))
    if not files:
        print("dist 目录下没有 PDF")
        return 1
    for path in files:
        reader = PdfReader(str(path))
        texts = [norm(p.extract_text()) for p in reader.pages]
        landscape = sum(
            1 for p in reader.pages if float(p.mediabox.width) > float(p.mediabox.height)
        )
        toc = next((i for i, t in enumerate(texts) if "目录" in t or "目録" in t), None)
        toc_page = "?" if toc is None else str(toc + 1)
        print(f"\n{path.name}")
        print(f"  页数 {len(reader.pages)}   横排插图页 {landscape}   目录在第 {toc_page} 页")
        print(f"  封面：{texts[0][:44]}")
        print(f"  末页：{texts[-1][:60]}")
        flags = []
        flags.append("【待确认】" if any("待确认" in t for t in texts) else "缺【待确认】")
        flags.append("183" if any("183" in t for t in texts) else "缺 183")
        flags.append("无替换字符" if not any("\ufffd" in t for t in texts) else "有替换字符")
        print(f"  检查：{' / '.join(flags)}")

        # 抽查目录里的前三条是否带页码
        if toc is not None:
            page_text = texts[toc]
            m = re.findall(r"(\d+\.?\d*)[　 ]?([^0-9]{2,20}?)(\d{1,2})(?=\D|$)", page_text[:400])
            print(f"  目录样例：{m[:3]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())