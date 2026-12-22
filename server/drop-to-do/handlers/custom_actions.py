from __future__ import annotations

from typing import Any, Dict

from . import DropContext, register_handler
from .ollama_client import generate_text


@register_handler("text")
async def handle_text(ctx: DropContext) -> Dict[str, Any]:
    """
    Default extensible handler for dropped plain text snippets.
    Customize this file to wire your own Windows/LAN automations, scripts, or agent tasks!
    """
    raw = (ctx.text or "").strip()
    if len(raw) < 24:
        return {"status": "fallback", "action": "text_passthrough", "bubbleText": "Text copied!"}

    prompt = (
        "Clean up formatting, fix obvious whitespace/line-break artifacts, and preserve exact meaning "
        "without adding commentary. Output ONLY the cleaned text:\n\n"
        f"{raw[:4000]}"
    )
    cleaned = await generate_text(prompt)
    if not cleaned:
        return {"status": "fallback", "action": "text_passthrough", "bubbleText": "Text copied!"}

    return {
        "status": "ok",
        "action": "text_clean",
        "clipboardText": cleaned,
        "bubbleText": "Text polished!",
    }


@register_handler("file")
async def handle_generic_file(ctx: DropContext) -> Dict[str, Any]:
    """
    Extensible hook for arbitrary dropped files (e.g. .csv, .json, .docx, .zip).
    Falls back cleanly to local Mac file-path copy until customized.
    """
    return {
        "status": "fallback",
        "action": "file_passthrough",
        "bubbleText": "File copied!",
    }
