from __future__ import annotations

import os
import shutil
from typing import Optional

import httpx
import uvicorn
from dotenv import load_dotenv
from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile
from pydantic import BaseModel

load_dotenv()

from handlers import DropContext, config, dispatch_drop, registered_kinds  # noqa: E402
from handlers import audio_transcribe, custom_actions, pdf_rename, url_digest, vision_ocr  # noqa: F401,E402
from handlers.live_bubble import generate_live_bubble  # noqa: E402
from handlers.ollama_client import list_ollama_models, pick_text_model, pick_vision_model  # noqa: E402
from handlers.system_metrics import (  # noqa: E402
    get_server_telemetry,
    is_gaming_mode,
    set_manual_gaming_mode,
)

app = FastAPI(title="Mac & Chibi Drop-to-Do Worker", version="2.0.0")


class GamingModeRequest(BaseModel):
    enabled: Optional[bool] = None


class BubbleContextRequest(BaseModel):
    characterID: Optional[str] = None
    characterDisplayName: str = "Chibi"
    bubbleKey: str = "idle"
    appCategory: str = "general"
    currentHour: int = 12
    isPluggedIn: bool = True
    batteryPercentage: int = 100
    isLowPowerMode: bool = False
    cpuUsagePercent: float = 0.0
    thermal: str = "nominal"
    continuousActiveMinutes: int = 0
    remoteGPUUsagePercent: float = 0.0
    isRemoteGamingMode: bool = False
    lateNightStreakDays: int = 0


def _verify_auth(authorization: Optional[str]) -> None:
    expected = os.getenv("DROP_AUTH_TOKEN", "").strip()
    if not expected:
        return
    if not authorization or authorization.strip() != f"Bearer {expected}":
        raise HTTPException(status_code=401, detail="Invalid or missing Bearer token")


async def _check_speaches() -> bool:
    try:
        async with httpx.AsyncClient(timeout=2.0) as client:
            resp = await client.get(f"{config.speaches_url}/health")
            if resp.status_code < 500:
                return True
            resp2 = await client.get(f"{config.speaches_url}/v1/models")
            return resp2.status_code < 500
    except Exception:
        return False


@app.get("/health")
async def health(authorization: Optional[str] = Header(default=None)):
    _verify_auth(authorization)
    ollama_ok, models = await list_ollama_models(timeout=2.0)
    speaches_ok = await _check_speaches()
    ffmpeg_ok = shutil.which("ffmpeg") is not None
    telemetry = await get_server_telemetry()

    vision_model = pick_vision_model(models) if ollama_ok else None
    text_model = pick_text_model(models) if ollama_ok else None

    parts = []
    if telemetry["gamingMode"]:
        parts.append("Gaming Mode")
    elif telemetry["gpuUtilizationPercent"] > 0:
        parts.append(f"GPU {telemetry['gpuUtilizationPercent']:.0f}%")
    if ollama_ok:
        parts.append(f"Ollama ({vision_model or text_model or 'ready'})")
    if speaches_ok:
        parts.append("Speaches")
    if ffmpeg_ok:
        parts.append("ffmpeg")

    message = f"Connected · {', '.join(parts)}" if parts else "Connected (start Ollama/Speaches for AI handlers)"
    return {
        "isReachable": True,
        "ollamaAvailable": ollama_ok,
        "visionModel": vision_model,
        "textModel": text_model,
        "speachesAvailable": speaches_ok,
        "ffmpegAvailable": ffmpeg_ok,
        "gpuUtilizationPercent": telemetry["gpuUtilizationPercent"],
        "gamingMode": telemetry["gamingMode"],
        "activeJobName": telemetry["activeJobName"],
        "capabilities": registered_kinds(),
        "message": message,
    }


@app.post("/v1/gaming-mode")
async def set_gaming_mode(
    payload: GamingModeRequest,
    authorization: Optional[str] = Header(default=None),
):
    _verify_auth(authorization)
    set_manual_gaming_mode(payload.enabled)
    return await get_server_telemetry()


@app.post("/v1/bubble")
async def live_bubble(
    payload: BubbleContextRequest,
    authorization: Optional[str] = Header(default=None),
):
    _verify_auth(authorization)
    data = payload.model_dump() if hasattr(payload, "model_dump") else payload.dict()
    return await generate_live_bubble(data)


@app.post("/v1/drop")
async def process_drop(
    kind: str = Form(...),
    filename: Optional[str] = Form(default=None),
    url: Optional[str] = Form(default=None),
    text: Optional[str] = Form(default=None),
    auto_rename_pdf: str = Form(default="true"),
    save_output_files: str = Form(default="true"),
    file: Optional[UploadFile] = File(default=None),
    authorization: Optional[str] = Header(default=None),
):
    _verify_auth(authorization)

    if await is_gaming_mode():
        return {"status": "gaming_mode", "action": "paused", "bubbleText": None}

    file_bytes: Optional[bytes] = None
    resolved_filename = filename
    if file is not None:
        file_bytes = await file.read()
        if not resolved_filename:
            resolved_filename = file.filename

    ctx = DropContext(
        kind=kind,
        filename=resolved_filename,
        file_bytes=file_bytes,
        url=url,
        text=text,
        auto_rename_pdf=(auto_rename_pdf.lower() == "true"),
        save_output_files=(save_output_files.lower() == "true"),
    )
    return await dispatch_drop(ctx)


if __name__ == "__main__":
    host = os.getenv("DROP_HOST", "0.0.0.0")
    port = int(os.getenv("DROP_PORT", "8787"))
    uvicorn.run(app, host=host, port=port)
