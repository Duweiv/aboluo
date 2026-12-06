"""报告排版工具：文档对象 + HTML/CSS 渲染。

只做三件事：
1. 用 ``Doc`` 按章节累积内容，同时记录标题（用于自动生成目录）；
2. 把表格、插图、代码块、提示框渲染成统一样式；
3. 输出可直接交给浏览器打印的 HTML（A4、中文、可跨页）。
"""

from __future__ import annotations

import html as html_lib
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets"

CSS = """
@page {
  size: A4;
  margin: 19mm 17mm 17mm 17mm;
}

/* 宽图单独占一页横排：A4 竖排只有 176mm 宽，架构图会挤到看不清 */
@page wide {
  size: A4 landscape;
  margin: 13mm 14mm 16mm 14mm;
}

* { box-sizing: border-box; }

body {
  margin: 0;
  font-family: "Microsoft YaHei", "PingFang SC", "Source Han Sans SC", "Noto Sans CJK SC", sans-serif;
  font-size: 10.5pt;
  line-height: 1.78;
  color: #1f2937;
  -webkit-print-color-adjust: exact;
  print-color-adjust: exact;
}

/* ------------------------------ 封面 ------------------------------ */
.cover { page-break-after: always; padding-top: 26mm; text-align: center; }
.cover .badge {
  display: inline-block; padding: 3px 14px; border: 1px solid #c9d8ff; border-radius: 999px;
  color: #3b6cf6; background: #eef3ff; font-size: 10pt; letter-spacing: 1px;
}
.cover h1 { font-size: 25pt; line-height: 1.5; margin: 16mm 0 4mm; border: 0; page-break-before: avoid; }
.cover .sub { font-size: 13pt; color: #475569; margin-bottom: 14mm; }
.cover .rule { width: 40mm; height: 3px; background: #3b6cf6; margin: 0 auto 12mm; }
.cover table { width: 118mm; margin: 0 auto; border-collapse: collapse; font-size: 10.5pt; }
.cover table td { border: 0; padding: 5px 8px; text-align: left; }
.cover table td:first-child { color: #64748b; width: 30mm; text-align: right; }
.cover .foot { margin-top: 26mm; color: #94a3b8; font-size: 9.5pt; }

/* ------------------------------ 目录 ------------------------------ */
.toc { page-break-after: always; }
.toc h2 { border: 0; margin-top: 0; }
.toc ol { list-style: none; padding-left: 0; margin: 0; }
.toc li { display: flex; align-items: baseline; gap: 6px; padding: 2.5px 0; font-size: 10.5pt; }
.toc li.lv1 { font-weight: 600; margin-top: 7px; }
.toc li.lv2 { padding-left: 16px; font-size: 10pt; color: #475569; }
.toc li.lv3 { padding-left: 32px; font-size: 9.5pt; color: #64748b; }
.toc .dots { flex: 1; border-bottom: 1px dotted #cbd5e1; transform: translateY(-3px); }
.toc .pg { color: #64748b; font-variant-numeric: tabular-nums; }

/* ------------------------------ 篇分隔页 ------------------------------ */
.part-page {
  page-break-before: always;
  page-break-after: always;
  text-align: center;
  padding-top: 58mm;
}
.part-page .kicker { color: #3b6cf6; letter-spacing: 4px; font-size: 10pt; }
.part-page h1.part {
  border: 0;
  font-size: 26pt;
  margin: 8mm 0 6mm;
  page-break-before: avoid;
  letter-spacing: 2px;
}
.part-page .part-sub { color: #64748b; font-size: 10.5pt; text-align: center; }
.part-page .part-rule { width: 36mm; height: 3px; background: #3b6cf6; margin: 0 auto 10mm; }

/* ------------------------------ 标题 ------------------------------ */
h1 {
  page-break-before: always;
  font-size: 17pt;
  margin: 0 0 6mm;
  padding-bottom: 3mm;
  border-bottom: 2px solid #3b6cf6;
  color: #0f172a;
  page-break-after: avoid;
}
h1:first-of-type { page-break-before: auto; }
h2 { font-size: 13pt; margin: 7mm 0 3mm; color: #1e293b; page-break-after: avoid; }
h3 { font-size: 11.5pt; margin: 5mm 0 2mm; color: #334155; page-break-after: avoid; }

p { margin: 0 0 2.4mm; text-align: justify; }
p.indent { text-indent: 2em; }
strong { color: #0f172a; }
a { color: #3b6cf6; text-decoration: none; }

ul, ol { margin: 0 0 3mm; padding-left: 6mm; }
li { margin-bottom: 1.2mm; text-align: justify; }

/* ------------------------------ 表格 ------------------------------ */
table.data {
  width: 100%;
  border-collapse: collapse;
  font-size: 9.2pt;
  margin: 2mm 0 3mm;
  page-break-inside: auto;
}
table.data th, table.data td {
  border: 1px solid #d5dded;
  padding: 3.2px 5px;
  vertical-align: top;
  text-align: left;
}
table.data th { background: #eef2f9; color: #334155; font-weight: 600; }
table.data tr { page-break-inside: avoid; }
/* 第一列通常是编号 / 字段名，不许折成「编/号」两行 */
table.data th:first-child, table.data td:first-child { white-space: nowrap; }
table.data td.num, table.data th.num { text-align: right; font-variant-numeric: tabular-nums; }
table.data caption, .tbl-cap {
  caption-side: bottom;
  text-align: center;
  color: #64748b;
  font-size: 9pt;
  padding-top: 2mm;
}
.tbl-cap { display: block; margin-top: -1mm; margin-bottom: 3mm; }

/* ------------------------------ 插图 ------------------------------ */
figure { margin: 3mm 0 4mm; page-break-inside: avoid; text-align: center; }
figure svg { max-width: 100%; height: auto; }
figcaption { color: #64748b; font-size: 9pt; margin-top: 2mm; }
.fig-mini svg { max-width: 100%; max-height: 128mm; }

/* 宽图：独立横排页，整页只放这一张图，字才能看清 */
.fig-wide {
  page: wide;
  page-break-before: always;
  page-break-after: always;
  page-break-inside: avoid;
  text-align: center;
}
.fig-wide svg { max-width: 100%; max-height: 170mm; height: auto; }
.fig-wide figcaption { color: #64748b; font-size: 9pt; margin-top: 2.5mm; }

/* ------------------------------ 代码 ------------------------------ */
pre {
  margin: 2mm 0 3mm;
  padding: 3mm 3.5mm;
  background: #f8fafc;
  border: 1px solid #e2e8f0;
  border-left: 3px solid #3b6cf6;
  border-radius: 4px;
  font-family: Consolas, "Cascadia Mono", "Courier New", monospace;
  font-size: 8.6pt;
  line-height: 1.6;
  white-space: pre-wrap;
  word-break: break-word;
  page-break-inside: avoid;
}
code { font-family: Consolas, "Cascadia Mono", monospace; font-size: 9pt; background: #f1f5f9; padding: 0 2px; border-radius: 3px; }

/* ------------------------------ 提示框 ------------------------------ */
.note {
  margin: 3mm 0;
  padding: 2.6mm 3.2mm;
  border-radius: 5px;
  font-size: 9.4pt;
  background: #f1f5fd;
  border-left: 3px solid #3b6cf6;
  page-break-inside: avoid;
}
.note.warn { background: #fffbeb; border-left-color: #f59e0b; }
.note.ok { background: #ecfdf5; border-left-color: #10b981; }
.note .t { font-weight: 700; margin-right: 4px; }

.meta-row { color: #64748b; font-size: 9pt; margin: -3mm 0 4mm; }
.kicker { color: #3b6cf6; font-size: 9.5pt; letter-spacing: 1px; margin-bottom: 1mm; }
"""

CTAIL = """
</body></html>"""

CHEAD = """<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<title>{title}</title>
<style>{css}</style>
</head><body>"""


def esc(text: str) -> str:
    return html_lib.escape(text)


class Doc:
    """按章节累积内容，并记录标题用于生成目录。"""

    def __init__(self, title: str):
        self.title = title
        self.parts: list[str] = []
        # (level, text, anchor)
        self.headings: list[tuple[int, str, str]] = []
        self._seq = 0
        # 完整报告分「篇」：篇为目录一级，章降为二级，节为三级
        self._in_part = False

    # ---------------- 结构 ----------------
    def _anchor(self, prefix: str = "s") -> str:
        self._seq += 1
        return f"{prefix}{self._seq}"

    def part(self, title: str, subtitle: str = "") -> None:
        """篇分隔页：独占一页，进目录但不带章号。"""
        self._in_part = True
        anchor = self._anchor("part-")
        self.headings.append((1, title, anchor))
        self.parts.append(
            f'<div class="part-page"><div class="kicker">PART</div>'
            f'<h1 class="part" id="{anchor}">{title}</h1>'
            f'<div class="part-rule"></div>'
            f'<p class="part-sub">{subtitle}</p></div>'
        )

    def h1(self, text: str) -> None:
        anchor = self._anchor("h1-")
        self.headings.append((2 if self._in_part else 1, text, anchor))
        self.parts.append(f'<h1 id="{anchor}">{text}</h1>')

    def h2(self, text: str) -> None:
        anchor = self._anchor("h2-")
        self.headings.append((3 if self._in_part else 2, text, anchor))
        self.parts.append(f'<h2 id="{anchor}">{text}</h2>')

    def h3(self, text: str) -> None:
        self.parts.append(f"<h3>{text}</h3>")

    def p(self, text: str, indent: bool = True) -> None:
        cls = ' class="indent"' if indent else ""
        self.parts.append(f"<p{cls}>{text}</p>")

    def raw(self, html: str) -> None:
        self.parts.append(html)

    def ul(self, items: list[str]) -> None:
        body = "".join(f"<li>{i}</li>" for i in items)
        self.parts.append(f"<ul>{body}</ul>")

    def ol(self, items: list[str]) -> None:
        body = "".join(f"<li>{i}</li>" for i in items)
        self.parts.append(f"<ol>{body}</ol>")

    def table(self, headers: list[str], rows: list[list[str]], caption: str = "", num_cols: tuple[int, ...] = ()):
        head = "".join(
            f'<th class="{"num" if i in num_cols else ""}">{h}</th>' for i, h in enumerate(headers)
        )
        body = []
        for row in rows:
            cells = "".join(
                f'<td class="{"num" if i in num_cols else ""}">{c}</td>' for i, c in enumerate(row)
            )
            body.append(f"<tr>{cells}</tr>")
        cap = f"<caption>{caption}</caption>" if caption else ""
        self.parts.append(
            f'<table class="data"><thead><tr>{head}</tr></thead><tbody>{"".join(body)}</tbody>{cap}</table>'
        )

    def figure(self, svg_name: str, caption: str, wide: bool = True) -> None:
        """插图。wide=True 时单独占一页横排，适合架构图、流程图这类信息量大的图。"""
        svg = (ASSETS / svg_name).read_text(encoding="utf-8")
        cls = "fig-wide" if wide else "fig-mini"
        self.parts.append(
            f'<figure class="{cls}">{svg}'
            f"<figcaption>{caption}</figcaption></figure>"
        )

    def code(self, text: str) -> None:
        self.parts.append(f"<pre>{esc(text.strip())}</pre>")

    def note(self, text: str, kind: str = "info", title: str = "") -> None:
        t = f'<span class="t">{title}</span>' if title else ""
        self.parts.append(f'<div class="note {kind}">{t}{text}</div>')

    # ---------------- 输出 ----------------
    def body_html(self, page_numbers: dict[str, str] | None = None) -> str:
        return "\n".join(self.parts)

    def toc_html(self, page_numbers: dict[str, str] | None = None) -> str:
        page_numbers = page_numbers or {}
        items = []
        for level, text, anchor in self.headings:
            pg = page_numbers.get(anchor, "")
            cls = {1: "lv1", 2: "lv2", 3: "lv3"}.get(level, "lv3")
            items.append(
                f'<li class="{cls}"><span>{text}</span><span class="dots"></span>'
                f'<span class="pg">{pg}</span></li>'
            )
        return f'<div class="toc"><h2>目　录</h2><ol>{"".join(items)}</ol></div>'

    def html(self, page_numbers: dict[str, str] | None = None) -> str:
        head = CHEAD.format(title=self.title, css=CSS)
        return head + self.toc_html(page_numbers) + self.body_html() + CTAIL


def cover_html(title: str, subtitle: str, meta: list[tuple[str, str]], badge: str, foot: str) -> str:
    rows = "".join(f"<tr><td>{k}</td><td>{v}</td></tr>" for k, v in meta)
    return (
        CHEAD.format(title=title, css=CSS)
        + f"""<div class="cover">
  <div class="badge">{badge}</div>
  <h1>{title}</h1>
  <div class="sub">{subtitle}</div>
  <div class="rule"></div>
  <table>{rows}</table>
  <div class="foot">{foot}</div>
</div>"""
        + CTAIL
    )