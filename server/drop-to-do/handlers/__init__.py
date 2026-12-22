from __future__ import annotations

import os
from dataclasses import dataclass
from typing import Any, Awaitable, Callable, Dict, Optional

HandlerFn = Callable[["DropContext"], Awaitable[Dict[str, Any]]]


@dataclass
class DropContext:
    kind: str
    filename: Optional[str]
    file_bytes: Optional[bytes]
    url: Optional[str]
    text: Optional[str]
    auto_rename_pdf: bool
    save_output_files: bool


class WorkerConfig:
    @property
    def ollama_url(self) -> str:
        return os.getenv("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")

    @property
    def ollama_vision_model(self) -> str:
        return os.getenv("OLLAMA_VISION_MODEL", "qwen2.5vl").strip()

    @property
    def ollama_text_model(self) -> str:
        return os.getenv("OLLAMA_TEXT_MODEL", "qwen2.5:7b").strip()

    @property
    def speaches_url(self) -> str:
        return os.getenv("SPEACHES_URL", "http://127.0.0.1:8000").rstrip("/")

    @property
    def speaches_model(self) -> str:
        return os.getenv("SPEACHES_MODEL", "Systran/faster-whisper-small").strip()

    @property
    def audio_mode(self) -> str:
        return os.getenv("AUDIO_MODE", "transcribe").strip().lower()

    @property
    def image_output_format(self) -> str:
        return os.getenv("IMAGE_OUTPUT_FORMAT", "markdown").strip().lower()


config = WorkerConfig()
_REGISTRY: Dict[str, HandlerFn] = {}


def register_handler(kind: str) -> Callable[[HandlerFn], HandlerFn]:
    """Decorator to plug any custom Drop-to-Do handler into the worker router."""
    def decorator(fn: HandlerFn) -> HandlerFn:
        _REGISTRY[kind.lower()] = fn
        return fn
    return decorator


def registered_kinds() -> list[str]:
    return sorted(_REGISTRY.keys())


async def dispatch_drop(ctx: DropContext) -> Dict[str, Any]:
    handler = _REGISTRY.get(ctx.kind.lower())
    if handler is None:
        return {
            "status": "fallback",
            "action": "passthrough",
            "bubbleText": "Copied locally!",
            "detail": f"No remote handler registered for kind '{ctx.kind}'",
        }
    return await handler(ctx)
