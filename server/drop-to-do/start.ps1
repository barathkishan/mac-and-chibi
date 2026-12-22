# Quick launcher for Windows PowerShell
$ErrorActionPreference = "Stop"

if (-not (Test-Path ".venv")) {
    python -m venv .venv
}

.\.venv\Scripts\Activate.ps1
pip install -q -r requirements.txt

if (-not (Test-Path ".env")) {
    Copy-Item ".env.example" ".env"
    Write-Host "Created .env from .env.example — edit models/tokens if desired."
}

Write-Host "Starting Mac & Chibi Drop-to-Do Worker on port 8787..."
python server.py
