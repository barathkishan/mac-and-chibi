from __future__ import annotations

import io
import re
import xml.etree.ElementTree as ET
from typing import Any, Dict, Optional

import httpx
from pypdf import PdfReader

from . import DropContext, register_handler
from .ollama_client import generate_text

ARXIV_RE = re.compile(r"(?<!\d)(\d{4}\.\d{4,5}(?:v\d+)?)(?!\d)")


def _clean_segment(text: str, max_len: int = 90) -> str:
    cleaned = re.sub(r"[\r\n\t]+", " ", text)
    cleaned = re.sub(r'[<>:"/\\|?*]', "", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" .-_")
    if len(cleaned) > max_len:
        cleaned = cleaned[:max_len].rstrip(" .-_")
    return cleaned


async def _lookup_arxiv(arxiv_id: str) -> Optional[str]:
    try:
        async with httpx.AsyncClient(timeout=4.5) as client:
            resp = await client.get(
                "https://export.arxiv.org/api/query",
                params={"id_list": arxiv_id},
            )
            if resp.status_code != 200:
                return None
            root = ET.fromstring(resp.text)
            ns = {"atom": "http://www.w3.org/2005/Atom"}
            entry = root.find("atom:entry", ns)
            if entry is None:
                return None
            title_el = entry.find("atom:title", ns)
            author_el = entry.find("atom:author/atom:name", ns)
            if title_el is None or not (title_el.text or "").strip():
                return None
            title = _clean_segment(title_el.text or "", max_len=110)
            author_full = (author_el.text or "").strip() if author_el is not None else ""
            author_last = _clean_segment(author_full.split()[-1], max_len=36) if author_full else ""
            if author_last and title:
                return f"{author_last} - {title}.pdf"
            return f"{title}.pdf" if title else None
    except Exception:
        return None


def _extract_pdf_preview(pdf_bytes: bytes) -> tuple[str, str, str]:
    reader = PdfReader(io.BytesIO(pdf_bytes))
    meta = reader.metadata or {}
    meta_title = str(meta.get("/Title") or "").strip()
    meta_author = str(meta.get("/Author") or "").strip()
    first_page = ""
    if reader.pages:
        first_page = (reader.pages[0].extract_text() or "")[:1800]
    return meta_author, meta_title, first_page


@register_handler("pdf")
async def handle_pdf(ctx: DropContext) -> Dict[str, Any]:
    filename = ctx.filename or "document.pdf"
    suggested: Optional[str] = None

    # 1. Fast arXiv ID lookup for messy paper downloads like 2403.01234.pdf
    match = ARXIV_RE.search(filename)
    if match:
        suggested = await _lookup_arxiv(match.group(1))

    # 2. Extract PDF metadata + first-page snippet & refine via Ollama
    if not suggested and ctx.file_bytes:
        try:
            meta_author, meta_title, first_page = _extract_pdf_preview(ctx.file_bytes)
        except Exception:
            meta_author, meta_title, first_page = "", "", ""

        prompt = (
            "Generate a single clean macOS filename for this PDF in the format:\n"
            "AuthorLastName - Concise Title.pdf\n"
            "If no clear author exists, output: Concise Title.pdf\n"
            "Output ONLY the filename with .pdf extension, no quotes or commentary.\n\n"
            f"Original filename: {filename}\n"
            f"Metadata author: {meta_author}\n"
            f"Metadata title: {meta_title}\n"
            f"First page excerpt:\n{first_page}\n"
        )
        llm_name = await generate_text(prompt)
        if llm_name:
            first_line = llm_name.splitlines()[0].strip().strip("`\"'")
            if first_line.lower().endswith(".pdf"):
                first_line = first_line[:-4]
            cleaned = _clean_segment(first_line, max_len=130)
            if cleaned:
                suggested = f"{cleaned}.pdf"

        # Pure metadata fallback if Ollama is offline
        if not suggested and meta_title:
            clean_title = _clean_segment(meta_title, max_len=110)
            clean_author = _clean_segment(meta_author.split(",")[0].split()[-1], max_len=36) if meta_author.split() else ""
            if clean_author and clean_title:
                suggested = f"{clean_author} - {clean_title}.pdf"
            elif clean_title:
                suggested = f"{clean_title}.pdf"

    if not suggested:
        return {
            "status": "fallback",
            "action": "pdf_rename",
            "bubbleText": "PDF copied!",
            "detail": "Could not infer cleaner PDF title",
        }

    return {
        "status": "ok",
        "action": "pdf_rename",
        "renameTo": suggested if ctx.auto_rename_pdf else None,
        "clipboardText": suggested,
        "bubbleText": f"Renamed PDF!" if ctx.auto_rename_pdf else "Title copied!",
        "detail": suggested,
    }
