# Mac & Chibi — Drop-to-Do LAN Worker Server

Supercharge Drag & Drop on **Mac & Chibi** over local Wi-Fi using your Windows PC (or any LAN machine running **Ollama** + **Speaches** + **Python**).

## What Works Out of the Box

| Drag onto Companion | Server Action | Result on Mac |
| --- | --- | --- |
| **PDF** (e.g. `2403.01234.pdf`) | arXiv lookup + `pypdf` + Ollama title extraction | Safely renames in-place to `Author - Title.pdf` + copies name |
| **Screenshot / Image** | Ollama Vision (`qwen2.5vl` / `llama3.2-vision`) | Table → Markdown/CSV, Equation → LaTeX, or clean OCR in clipboard |
| **Audio clip** (`.m4a`, `.mp3`, `.wav`, …) | Speaches (`/v1/audio/transcriptions`) + optional `ffmpeg` | Transcript straight into clipboard (and optional compressed MP3 saved beside original) |
| **URL** | Safe page fetch + Ollama digest | Title + clean Markdown bullet summary in clipboard |
| **Custom** | Edit `handlers/custom_actions.py` | Plug in any Python worker or Windows automation via `@register_handler(...)` |

> Hold **`⌥ Option`** while dropping on your Mac to bypass Drop-to-Do and perform instant local Drop-to-Clipboard. If the server is offline, Mac & Chibi automatically falls back to local Drop-to-Clipboard.

## 2-Minute Windows Setup

1. Ensure **Ollama** (e.g. `ollama pull qwen2.5vl` and `ollama pull qwen2.5:7b`) and optionally **Speaches** (`http://127.0.0.1:8000`) are running on your Windows PC.
2. Copy `server/drop-to-do/` to your Windows PC and run:
   ```powershell
   .\start.ps1
   ```
3. Allow TCP port `8787` on your Private LAN firewall in Windows Defender (or set a custom `DROP_PORT` + `DROP_AUTH_TOKEN` in `.env`).
4. Find your Windows LAN IP (`ipconfig`, e.g. `192.168.1.50`).
5. On your Mac, open **Mac & Chibi → Menu Bar → Settings… (`⌘,`) → Drop-to-Do**:
   - Enable **Remote Drop-to-Do**
   - Enter `http://192.168.1.50:8787` (and token if configured)
   - Click **Test Connection** — confirm Ollama / Speaches badges turn green!

## v2 Worker Extensions

### GPU Sensing (`GET /health`)
- Reports `gpuUtilizationPercent` (cached 4s via `nvidia-smi`; safely returns `0.0` when unavailable), `gamingMode`, and optional `activeJobName` (via `ACTIVE_JOB_NAME` env var).
- Status `message` automatically includes `Gaming Mode` when active, or `GPU <N>%` when GPU load is above `0%`.

### Gaming Mode (`POST /v1/gaming-mode`)
- While Gaming Mode is active, `POST /v1/drop` immediately returns `{"status": "gaming_mode", "action": "paused", "bubbleText": null}` and `POST /v1/bubble` returns `{"status": "gaming_mode", "phrase": null}` with **zero** Ollama, Speaches, or ffmpeg calls.
- Precedence order:
  1. Manual override via `POST /v1/gaming-mode` (Bearer-auth protected): `{"enabled": true | false | null}` (`null` resets to auto)
  2. `GAMING_MODE=true|1|yes` in `.env`
  3. Windows-only `tasklist` check (cached 5s) against comma-separated `GAMING_PROCESSES` in `.env`

### Live Bubbles (`POST /v1/bubble`)
- Bearer-auth protected endpoint accepting a sanitized `BubbleContext` JSON payload (`characterDisplayName`, `bubbleKey`, `appCategory`, `currentHour`, `cpuUsagePercent`, `continuousActiveMinutes`, `remoteGPUUsagePercent`, `lateNightStreakDays`).
- Uses `OLLAMA_BUBBLE_MODEL` (falling back to `OLLAMA_TEXT_MODEL`) with a `4.0s` timeout, `temperature: 0.7`, and `num_predict: 20`.
- Returns `{"status": "ok", "phrase": "..."}` (cleaned single line, max 36 chars), `{"status": "gaming_mode", "phrase": null}`, or `{"status": "fallback", "phrase": null}`.

### Mac Companion Notifications (`notify_mac.py` & `scripts/chibi-notify.sh`)
- `notify_mac.py` is a stdlib-only CLI for Windows agents or training scripts to ping your Mac companion webhook:
  ```powershell
  python notify_mac.py --type agent_done --title "Training" --message "Epoch 10 finished"
  ```
  Supports `MAC_CHIBI_WEBHOOK_URL` / `--url` (default `http://127.0.0.1:8788`), `MAC_CHIBI_WEBHOOK_TOKEN` / `--token`, `--timeout`, and `--strict`. Exits `0` gracefully if the Mac is offline unless `--strict` is set.
- On macOS terminals and Git hooks, use `./scripts/chibi-notify.sh <build_success|build_failed|agent_done|agent_waiting> [message] [title]` (reads `CHIBI_WEBHOOK_URL` and optional `CHIBI_WEBHOOK_TOKEN`).

## Adding Your Own Custom Actions

Create a function decorated with `@register_handler("file")` (or any supported kind) in `handlers/custom_actions.py` returning:

```json
{
  "status": "ok",
  "clipboardText": "Result copied to Mac clipboard",
  "renameTo": "Optional Safe Basename.ext",
  "outputFile": { "filename": "output.csv", "base64Data": "..." },
  "bubbleText": "Done!"
}
```
