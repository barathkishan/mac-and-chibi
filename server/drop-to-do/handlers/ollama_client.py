from __future__ import annotations

import base64
from typing import List, Optional, Tuple
import httpx

from . import config

VISION_HINTS = ("vl", "vision", "llava", "minicpm-v", "moondream", "bakllava", "gemma3", "pixtral")


async def list_ollama_models(timeout: float = 2.5) -> Tuple[bool, List[str]]:
    try:
        async with httpx.AsyncClient(timeout=timeout) as client:
            resp = await client.get(f"{config.ollama_url}/api/tags")
            if resp.status_code != 200:
                return False, []
            payload = resp.json()
            names = [m.get("name", "") for m in payload.get("models", []) if m.get("name")]
            return True, names
    except Exception:
        return False, []


def pick_vision_model(models: List[str]) -> Optional[str]:
    preferred = config.ollama_vision_model
    if preferred and any(m == preferred or m.startswith(f"{preferred}:") for m in models):
        for m in models:
            if m == preferred or m.startswith(f"{preferred}:"):
                return m
    for m in models:
        lower = m.lower()
        if any(h in lower for h in VISION_HINTS):
            return m
    return preferred if models else None


def pick_text_model(models: List[str]) -> Optional[str]:
    preferred = config.ollama_text_model
    if preferred and any(m == preferred or m.startswith(f"{preferred}:") for m in models):
        for m in models:
            if m == preferred or m.startswith(f"{preferred}:"):
                return m
    return models[0] if models else None


async def generate_text(prompt: str, system: Optional[str] = None, timeout: float = 22.0) -> Optional[str]:
    ok, models = await list_ollama_models(timeout=2.0)
    if not ok or not models:
        return None
    model = pick_text_model(models)
    if not model:
        return None

    body = {
        "model": model,
        "prompt": prompt,
        "stream": False,
        "options": {"temperature": 0.2, "num_predict": 512},
    }
    if system:
        body["system"] = system

    async with httpx.AsyncClient(timeout=timeout) as client:
        resp = await client.post(f"{config.ollama_url}/api/generate", json=body)
        resp.raise_for_status()
        return (resp.json().get("response") or "").strip()


async def generate_vision(
    image_bytes: bytes,
    prompt: str,
    timeout: float = 28.0,
) -> Optional[str]:
    ok, models = await list_ollama_models(timeout=2.0)
    if not ok or not models:
        return None
    model = pick_vision_model(models)
    if not model:
        return None

    encoded = base64.b64encode(image_bytes).decode("ascii")
    body = {
        "model": model,
        "prompt": prompt,
        "images": [encoded],
        "stream": False,
        "options": {"temperature": 0.1, "num_predict": 1024},
    }
    async with httpx.AsyncClient(timeout=timeout) as client:
        resp = await client.post(f"{config.ollama_url}/api/generate", json=body)
        resp.raise_for_status()
        return (resp.json().get("response") or "").strip()
