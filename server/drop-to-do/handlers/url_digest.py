from __future__ import annotations

import re
from typing import Any, Dict

import httpx
from bs4 import BeautifulSoup

from . import DropContext, register_handler
from .ollama_client import generate_text


@register_handler("url")
async def handle_url(ctx: DropContext) -> Dict[str, Any]:
    target_url = (ctx.url or ctx.text or "").strip()
    if not target_url.startswith(("http://", "https://")):
        return {"status": "fallback", "action": "url_digest", "bubbleText": "Link copied!"}

    page_title = ""
    body_text = ""
    try:
        async with httpx.AsyncClient(timeout=8.0, follow_redirects=True) as client:
            resp = await client.get(
                target_url,
                headers={"User-Agent": "MacAndChibi-DropToDo/2.0"},
            )
            if resp.status_code == 200 and "text" in resp.headers.get("content-type", ""):
                soup = BeautifulSoup(resp.text[:150_000], "html.parser")
                for tag in soup(["script", "style", "noscript", "nav", "footer"]):
                    tag.decompose()
                page_title = (soup.title.string or "").strip() if soup.title and soup.title.string else ""
                body_text = re.sub(r"\s+", " ", soup.get_text(" ", strip=True))[:4000]
    except Exception:
        pass

    if not body_text:
        return {"status": "fallback", "action": "url_digest", "bubbleText": "Link copied!"}

    prompt = (
        "Summarize this web page into clean Markdown with:\n"
        "1. A Markdown title link `[Title](URL)`\n"
        "2. 3 to 5 concise bullet points capturing the key takeaways.\n"
        "Output ONLY the Markdown.\n\n"
        f"URL: {target_url}\n"
        f"Title: {page_title}\n"
        f"Content:\n{body_text}\n"
    )
    summary = await generate_text(prompt)
    if not summary:
        fallback_md = f"[{page_title or target_url}]({target_url})"
        return {
            "status": "ok",
            "action": "url_title_link",
            "clipboardText": fallback_md,
            "bubbleText": "Markdown link copied!",
        }

    return {
        "status": "ok",
        "action": "url_digest",
        "clipboardText": summary,
        "bubbleText": "URL summarized!",
    }
