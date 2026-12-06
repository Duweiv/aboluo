"""文档解析：把上传的 txt / docx / pdf 转成纯文本。

支持范围（与产品需求一致）：
* .txt：自动识别编码（UTF-8 / UTF-8-BOM / GBK / GB18030 / Big5）
* .docx：正文段落 + 表格单元格（python-docx）
* .pdf：仅支持"可复制"的文本型 PDF（pypdf 文本层）；扫描件会给出明确提示
"""

from __future__ import annotations

import io
import re
from pathlib import PurePath

from docx import Document  # python-docx
from pypdf import PdfReader

from ..config import get_settings

SUPPORTED_SUFFIXES = {".txt", ".docx", ".pdf"}
TEXT_ENCODINGS = ("utf-8-sig", "utf-8", "gb18030", "gbk", "big5", "latin-1")


class DocumentError(Exception):
    """文档解析相关的可预期错误（会被转成 4xx 响应）。"""

    def __init__(self, message: str, *, status_code: int = 400, code: str = "document_error"):
        super().__init__(message)
        self.message = message
        self.status_code = status_code
        self.code = code


def _decode_text(raw: bytes) -> str:
    """按常见中文编码依次尝试解码，全部失败时用替换字符兜底。"""
    for encoding in TEXT_ENCODINGS:
        try:
            return raw.decode(encoding)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


def _read_txt(raw: bytes) -> str:
    return _decode_text(raw)


def _read_docx(raw: bytes) -> str:
    """读取 docx：段落按行拼接，表格按" | "拼接单元格。"""
    try:
        document = Document(io.BytesIO(raw))
    except Exception as exc:  # 损坏的 docx / 实为 doc 老格式
        raise DocumentError(
            "无法解析该 docx 文件（可能已损坏或实际是旧版 .doc 格式），请另存为 .docx 后重试",
            code="docx_parse_error",
        ) from exc

    lines: list[str] = []
    for paragraph in document.paragraphs:
        text = paragraph.text.strip()
        if text:
            lines.append(text)

    # 表格里经常是课程表，逐行拼接单元格
    for table in document.tables:
        for row in table.rows:
            cells = [c.text.strip().replace("\n", " ") for c in row.cells]
            if any(cells):
                lines.append(" | ".join(cells))

    return "\n".join(lines)


def _read_pdf(raw: bytes) -> str:
    """读取 PDF 文本层；若无文本层（扫描件）则抛出提示性错误。"""
    try:
        reader = PdfReader(io.BytesIO(raw))
    except Exception as exc:
        raise DocumentError("无法解析该 PDF 文件，可能已加密或损坏", code="pdf_parse_error") from exc

    if getattr(reader, "is_encrypted", False):
        try:
            reader.decrypt("")  # 尝试空密码（部分 PDF 只设置了权限密码）
        except Exception as exc:
            raise DocumentError("该 PDF 已加密，请先解除密码保护", code="pdf_encrypted") from exc

    chunks: list[str] = []
    for page in reader.pages:
        try:
            chunks.append(page.extract_text() or "")
        except Exception:
            # 个别页面解析失败不影响其它页面
            continue

    text = "\n".join(chunks)
    # 少于 20 个有效字符基本可判定为扫描件 / 图片型 PDF
    if len(re.sub(r"\s", "", text)) < 20:
        raise DocumentError(
            "该 PDF 没有可复制的文本层（可能是扫描件/图片）。请改用文字版 PDF，或直接粘贴文本",
            status_code=422,
            code="pdf_no_text_layer",
        )
    return text


def normalize_text(text: str) -> str:
    """统一换行、压缩多余空行与行内空白，便于后续按行解析。"""
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = text.replace("\u3000", " ")  # 全角空格
    lines = [re.sub(r"[ \t]+", " ", line).strip() for line in text.split("\n")]
    # 连续空行合并为一个，并去掉首尾空行
    result: list[str] = []
    for line in lines:
        if not line and result and not result[-1]:
            continue
        result.append(line)
    return "\n".join(result).strip()


def extract_text_from_bytes(filename: str, raw: bytes) -> str:
    """入口函数：根据扩展名选择解析器，返回归一化后的纯文本。"""
    if not raw:
        raise DocumentError("文件内容为空", code="empty_file")

    settings = get_settings()
    if len(raw) > settings.max_upload_bytes:
        raise DocumentError(
            f"文件过大（上限 {settings.max_upload_bytes // (1024 * 1024)}MB）",
            status_code=413,
            code="file_too_large",
        )

    suffix = PurePath(filename or "").suffix.lower()
    if suffix not in SUPPORTED_SUFFIXES:
        raise DocumentError(
            f"暂不支持 {suffix or '该'} 格式，仅支持 .txt / .docx / .pdf（文本型）",
            status_code=415,
            code="unsupported_type",
        )

    if suffix == ".txt":
        text = _read_txt(raw)
    elif suffix == ".docx":
        text = _read_docx(raw)
    else:
        text = _read_pdf(raw)

    text = normalize_text(text)
    if not text:
        raise DocumentError("未能从文件中提取到任何文本", status_code=422, code="no_text")
    return text