"""给打印出来的 PDF 补页码。

浏览器命令行打印（--print-to-pdf）可以带页眉页脚，但页眉里会印出文件路径，很难看；
CDP 的 printToPDF 虽然能自定义模板，在受限环境里又容易卡住。所以改成：
浏览器只负责排版，页码由这里用 pypdf 叠一个文字层加上去。
"""

from __future__ import annotations

from pathlib import Path

from pypdf import PageObject, PdfReader, PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject


def _overlay(writer: PdfWriter, width: float, height: float, label: str, size: float = 9.0):
    """生成一个只有页码的透明页。"""
    page = PageObject.create_blank_page(width=width, height=height)

    font = DictionaryObject(
        {
            NameObject("/Type"): NameObject("/Font"),
            NameObject("/Subtype"): NameObject("/Type1"),
            NameObject("/BaseFont"): NameObject("/Helvetica"),
            NameObject("/Encoding"): NameObject("/WinAnsiEncoding"),
        }
    )
    page[NameObject("/Resources")] = DictionaryObject(
        {NameObject("/Font"): DictionaryObject({NameObject("/F1"): font})}
    )

    # Helvetica 9pt 下数字与斜杠的平均宽度约 0.5em，够用来居中
    text_width = len(label) * size * 0.5
    x = (width - text_width) / 2
    y = 26.0
    content = f"BT /F1 {size} Tf 1 0 0 1 {x:.2f} {y:.2f} Tm ({label}) Tj ET"
    stream = DecodedStreamObject()
    stream.set_data(content.encode("latin-1"))
    page[NameObject("/Contents")] = writer._add_object(stream)
    return page


def stamp_page_numbers(src: Path, dst: Path, *, start: int = 1, skip_first: int = 0) -> int:
    """把「当前页 / 总页数」印在每页底部，返回总页数。

    skip_first：前 N 页不编号（封面）。
    """
    reader = PdfReader(str(src))
    total_pages = len(reader.pages)
    writer = PdfWriter()

    for index, page in enumerate(reader.pages):
        writer.add_page(page)
        if index < skip_first:
            continue
        number = start + (index - skip_first)
        label = f"{number} / {total_pages - skip_first}"
        width = float(page.mediabox.width)
        height = float(page.mediabox.height)
        overlay = _overlay(writer, width, height, label)
        writer.pages[-1].merge_page(overlay)

    with dst.open("wb") as fh:
        writer.write(fh)
    return total_pages