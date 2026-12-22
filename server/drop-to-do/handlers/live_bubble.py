from __future__ import annotations

import os
import re
import time
from typing import Any, Dict, Optional

import httpx

from . import config
from .ollama_client import list_ollama_models, pick_text_model
from .system_metrics import is_gaming_mode

_MAX_OUTPUT_CHARS = 36
_TOTAL_TIMEOUT_SECONDS = 4.0
_WHITESPACE_RE = re.compile(r"\s+")
_DISALLOWED_CHARS_RE = re.compile(r'[`"\u201c\u201d]')


def _clean_field(value: Any, default: str = "unknown", max_len: int = 48) -> str:
    if value is None:
        return default
    cleaned = _WHITESPACE_RE.sub(" ", str(value)).strip()
    if not cleaned:
        return default
    return cleaned[:max_len]


def _clean_float(value: Any, default: float = 0.0) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return default


def _clean_int(value: Any, default: int = 0) -> int:
    try:
        return int(round(float(value)))
    except (TypeError, ValueError):
        return default


def _build_prompt(context: Dict[str, Any]) -> str:
    character = _clean_field(context.get("characterDisplayName"), default="Chibi", max_len=32)
    bubble_key = _clean_field(context.get("bubbleKey"), default="idle", max_len=40)
    app_category = _clean_field(context.get("appCategory"), default="general", max_len=32)
    current_hour = _clean_int(context.get("currentHour"), default=12)
    cpu_percent = _clean_float(context.get("cpuUsagePercent"), default=0.0)
    active_minutes = _clean_int(context.get("continuousActiveMinutes"), default=0)
    remote_gpu = _clean_float(context.get("remoteGPUUsagePercent"), default=0.0)
    late_streak = _clean_int(context.get("lateNightStreakDays"), default=0)

    return (
        f"You are {character}, a tiny playful desktop companion.\n"
        f"Context: event={bubble_key}, app={app_category}, hour={current_hour}, "
        f"mac_cpu={cpu_percent:.0f}%, active_min={active_minutes}, "
        f"remote_gpu={remote_gpu:.0f}%, late_night_streak_days={late_streak}.\n"
        "Write one punchy in-character comic speech bubble line (3-6 words, <= 34 chars). "
        "No quotes, no markdown, no explanation, emojis only if natural. Output only the line."
    )


def _sanitize_phrase(raw: Optional[str]) -> Optional[str]:
    if not raw:
        return None

    first_line = ""
    for line in raw.splitlines():
        candidate = line.strip()
        if candidate:
            first_line = candidate
            break
    if not first_line:
        return None

    cleaned = _DISALLOWED_CHARS_RE.sub("", first_line)
    cleaned = _WHITESPACE_RE.sub(" ", cleaned).strip().strip("'\u2018\u2019").strip()
    if not cleaned:
        return None

    if len(cleaned) > _MAX_OUTPUT_CHARS:
        cutoff = cleaned.rfind(" ", 0, _MAX_OUTPUT_CHARS + 1)
        if cutoff >= _MAX_OUTPUT_CHARS // 2:
            cleaned = cleaned[:cutoff]
        else:
            cleaned = cleaned[:_MAX_OUTPUT_CHARS]
        cleaned = cleaned.rstrip(" ,;:-'\u2018\u2019").strip()

    return cleaned or None


async def _resolve_bubble_model(remaining_timeout: float) -> Optional[str]:
    override = os.getenv("OLLAMA_BUBBLE_MODEL", "").strip()
    if override:
        return override

    probe_timeout = min(1.2, max(0.3, remaining_timeout * 0.35))
    ok, models = await list_ollama_models(timeout=probe_timeout)
    if not ok or not models:
        return None
    return pick_text_model(models)


async def generate_live_bubble(context: Dict[str, Any]) -> Dict[str, Any]:
    """Generate a short in-character live bubble phrase via Ollama, respecting Gaming Mode."""
    if await is_gaming_mode():
        return {"status": "gaming_mode", "phrase": None}

    deadline = time.monotonic() + _TOTAL_TIMEOUT_SECONDS
    try:
        model = await _resolve_bubble_model(deadline - time.monotonic())
        if not model:
            return {"status": "fallback", "phrase": None}

        remaining = deadline - time.monotonic()
        if remaining <= 0.25:
            return {"status": "fallback", "phrase": None}

        body: Dict[str, Any] = {
            "model": model,
            "prompt": _build_prompt(context),
            "stream": False,
            "options": {"temperature": 0.7, "num_predict": 20},
        }
        async with httpx.AsyncClient(timeout=remaining) as client:
            resp = await client.post(f"{config.ollama_url}/api/generate", json=body)
            resp.raise_for_status()
            raw = resp.json().get("response")
    except Exception:
        return {"status": "fallback", "phrase": None}

    cleaned = _sanitize_phrase(raw if isinstance(raw, str) else None)
    if not cleaned:
        return {"status": "fallback", "phrase": None}
    return {"status": "ok", "phrase": cleaned}
