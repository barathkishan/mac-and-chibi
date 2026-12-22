from __future__ import annotations

import asyncio
import csv
import io
import os
import shutil
import sys
import time
from typing import Any, Dict, Optional

_GPU_CACHE_TTL_SECONDS = 4.0
_TASKLIST_CACHE_TTL_SECONDS = 5.0

_manual_gaming_mode: Optional[bool] = None
_gpu_cache_value: float = 0.0
_gpu_cache_timestamp: float = 0.0
_tasklist_cache_value: bool = False
_tasklist_cache_timestamp: float = 0.0
_tasklist_cache_key: tuple[str, ...] = ()


def set_manual_gaming_mode(value: Optional[bool]) -> None:
    """Override Gaming Mode manually (`True`, `False`, or `None` for auto)."""
    global _manual_gaming_mode
    _manual_gaming_mode = value


def get_manual_gaming_mode() -> Optional[bool]:
    """Return the current manual Gaming Mode override, or `None` for auto."""
    return _manual_gaming_mode


def _parse_bool_env(name: str) -> bool:
    return os.getenv(name, "").strip().lower() in {"true", "1", "yes"}


def _parse_gaming_processes() -> tuple[str, ...]:
    raw = os.getenv("GAMING_PROCESSES", "")
    items = [part.strip().lower() for part in raw.split(",") if part.strip()]
    return tuple(sorted(set(items)))


async def _run_command(args: list[str], timeout: float = 2.0) -> Optional[str]:
    proc: Optional[asyncio.subprocess.Process] = None
    try:
        proc = await asyncio.create_subprocess_exec(
            *args,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        stdout, _ = await asyncio.wait_for(proc.communicate(), timeout=timeout)
        if proc.returncode != 0:
            return None
        return stdout.decode("utf-8", errors="replace")
    except asyncio.TimeoutError:
        if proc is not None and proc.returncode is None:
            proc.kill()
            try:
                await proc.wait()
            except Exception:
                pass
        return None
    except (FileNotFoundError, OSError):
        return None


async def get_gpu_utilization_percent(force_refresh: bool = False) -> float:
    """Return cached NVIDIA GPU utilization percentage (0.0–100.0), or 0.0 if unavailable."""
    global _gpu_cache_value, _gpu_cache_timestamp

    now = time.monotonic()
    if not force_refresh and _gpu_cache_timestamp > 0.0 and (now - _gpu_cache_timestamp) < _GPU_CACHE_TTL_SECONDS:
        return _gpu_cache_value

    if shutil.which("nvidia-smi") is None:
        _gpu_cache_value = 0.0
        _gpu_cache_timestamp = now
        return 0.0

    output = await _run_command(
        ["nvidia-smi", "--query-gpu=utilization.gpu", "--format=csv,noheader,nounits"],
        timeout=2.0,
    )
    utilization = 0.0
    if output:
        readings: list[float] = []
        for line in output.splitlines():
            token = line.strip()
            if not token:
                continue
            try:
                value = float(token)
            except ValueError:
                continue
            readings.append(max(0.0, min(100.0, value)))
        if readings:
            utilization = round(max(readings), 1)

    _gpu_cache_value = utilization
    _gpu_cache_timestamp = time.monotonic()
    return utilization


async def _is_gaming_process_running(processes: tuple[str, ...]) -> bool:
    """Check running Windows processes via `tasklist` (cached for 5s, non-blocking)."""
    global _tasklist_cache_value, _tasklist_cache_timestamp, _tasklist_cache_key

    if sys.platform != "win32" or not processes or shutil.which("tasklist") is None:
        return False

    now = time.monotonic()
    if (
        _tasklist_cache_timestamp > 0.0
        and _tasklist_cache_key == processes
        and (now - _tasklist_cache_timestamp) < _TASKLIST_CACHE_TTL_SECONDS
    ):
        return _tasklist_cache_value

    targets: set[str] = set()
    for name in processes:
        targets.add(name)
        if not name.endswith(".exe"):
            targets.add(f"{name}.exe")

    output = await _run_command(["tasklist", "/FO", "CSV", "/NH"], timeout=2.5)
    found = False
    if output:
        reader = csv.reader(io.StringIO(output))
        for row in reader:
            if not row:
                continue
            image_name = row[0].strip().lower()
            if image_name in targets:
                found = True
                break

    _tasklist_cache_value = found
    _tasklist_cache_timestamp = time.monotonic()
    _tasklist_cache_key = processes
    return found


async def is_gaming_mode() -> bool:
    """Determine whether the worker should pause heavy tasks for Gaming Mode."""
    manual = get_manual_gaming_mode()
    if manual is not None:
        return manual

    if _parse_bool_env("GAMING_MODE"):
        return True

    if sys.platform == "win32":
        processes = _parse_gaming_processes()
        if processes:
            return await _is_gaming_process_running(processes)

    return False


async def get_server_telemetry() -> Dict[str, Any]:
    """Return GPU utilization, Gaming Mode status, and optional active job name."""
    gpu_util, gaming = await asyncio.gather(
        get_gpu_utilization_percent(),
        is_gaming_mode(),
    )
    active_job = os.getenv("ACTIVE_JOB_NAME", "").strip() or None
    return {
        "gpuUtilizationPercent": gpu_util,
        "gamingMode": gaming,
        "activeJobName": active_job,
    }
