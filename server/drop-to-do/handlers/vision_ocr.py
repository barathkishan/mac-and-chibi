from __future__ import annotations

import re
from typing import Any, Dict

from . import DropContext, config, register_handler
from .ollama_client import generate_vision


def _strip_code_fence(text: str) -> str:
    stripped = text.strip()
    m = re.match(r"^```[a-zA-Z0-9_-]*\n([\s\S]*?)\n```$", stripped)
    return m.group(1).strip() if m else stripped


@register_handler("image")
async def handle_image(ctx: DropContext) -> Dict[str, Any]:
    if not ctx.file_bytes:
        return {
            "status": "fallback",
            "action": "vision_ocr",
            "bubbleText": "Image copied!",
        }

    table_mode = "CSV" if config.image_output_format == "csv" else "clean GitHub-flavored Markdown table"
    prompt = (
        "Inspect this screenshot/image carefully and extract its structured content cleanly.\n"
        f"- If it contains a table, output ONLY a {table_mode}.\n"
        "- If it contains math equations or formulas, output ONLY clean LaTeX.\n"
        "- If it contains code or terminal text, output ONLY the exact text/code.\n"
        "- Otherwise output clean Markdown OCR of all visible text.\n"
        "Do NOT add introductory phrases or explanations."
    )

    result = await generate_vision(ctx.file_bytes, prompt)
    if not result:
        return {
            "status": "fallback",
            "action": "vision_ocr",
            "bubbleText": "Vision offline — copied!",
            "detail": "No Ollama vision model responded",
        }

    cleaned = _strip_code_fence(result)
    if "|" in cleaned and "---" in cleaned:
        bubble = "Table -> Markdown!"
    elif "$$" in cleaned or "\\frac" in cleaned or "\\sum" in cleaned:
        bubble = "Equation -> LaTeX!"
    elif config.image_output_format == "csv" and "," in cleaned:
        bubble = "Table -> CSV!"
    else:
        bubble = "OCR copied!"

    return {
        "status": "ok",
        "action": "vision_ocr",
        "clipboardText": cleaned,
        "bubbleText": bubble,
    }
