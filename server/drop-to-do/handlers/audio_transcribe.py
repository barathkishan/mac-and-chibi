from __future__ import annotations

import asyncio
import base64
import os
import shutil
import tempfile
from pathlib import Path
from typing import Any, Dict, Optional

import httpx

from . import DropContext, config, register_handler


async def _transcribe_with_speaches(audio_bytes: bytes, filename: str) -> Optional[str]:
    try:
        files = {"file": (filename, audio_bytes, "application/octet-stream")}
        data = {"model": config.speaches_model, "response_format": "json"}
        async with httpx.AsyncClient(timeout=28.0) as client:
            resp = await client.post(
                f"{config.speaches_url}/v1/audio/transcriptions",
                files=files,
                data=data,
            )
            if resp.status_code != 200:
                return None
            payload = resp.json()
            text = (payload.get("text") or "").strip()
            return text or None
    except Exception:
        return None


async def _compress_with_ffmpeg(audio_bytes: bytes, filename: str) -> Optional[Dict[str, str]]:
    if shutil.which("ffmpeg") is None:
        return None

    stem = Path(filename).stem or "audio"
    suffix = Path(filename).suffix or ".wav"
    with tempfile.TemporaryDirectory() as tmpdir:
        src = Path(tmpdir) / f"in{suffix}"
        dst = Path(tmpdir) / f"{stem}_compressed.mp3"
        src.write_bytes(audio_bytes)
        proc = await asyncio.create_subprocess_exec(
            "ffmpeg", "-y", "-i", str(src), "-ac", "1", "-b:a", "96k", str(dst),
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        await proc.wait()
        if proc.returncode != 0 or not dst.exists():
            return None
        return {
            "filename": f"{stem}_compressed.mp3",
            "base64Data": base64.b64encode(dst.read_bytes()).decode("ascii"),
        }


@register_handler("audio")
async def handle_audio(ctx: DropContext) -> Dict[str, Any]:
    if not ctx.file_bytes:
        return {"status": "fallback", "action": "audio", "bubbleText": "Audio copied!"}

    filename = ctx.filename or "clip.m4a"
    mode = config.audio_mode
    transcript: Optional[str] = None
    output_file: Optional[Dict[str, str]] = None

    if mode in ("transcribe", "both"):
        transcript = await _transcribe_with_speaches(ctx.file_bytes, filename)

    if mode in ("compress", "both") and ctx.save_output_files:
        output_file = await _compress_with_ffmpeg(ctx.file_bytes, filename)

    if not transcript and not output_file:
        return {
            "status": "fallback",
            "action": "audio",
            "bubbleText": "Speaches offline — copied!",
            "detail": f"Speaches at {config.speaches_url} unreachable",
        }

    if transcript and output_file:
        bubble = "Transcribed & compressed!"
    elif transcript:
        bubble = "Transcribed!"
    else:
        bubble = "Audio compressed!"

    return {
        "status": "ok",
        "action": f"audio_{mode}",
        "clipboardText": transcript,
        "outputFile": output_file,
        "bubbleText": bubble,
    }
