#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <build_success|build_failed|agent_done|agent_waiting> [message] [title]" >&2
  exit 1
fi

EVENT_TYPE="$1"
MESSAGE="${2:-}"
TITLE="${3:-}"
BASE_URL="${CHIBI_WEBHOOK_URL:-http://127.0.0.1:8788}"
TOKEN="${CHIBI_WEBHOOK_TOKEN:-}"

if [[ "$BASE_URL" =~ ^https?://[^/]+/?$ ]]; then
  ENDPOINT="${BASE_URL%/}/v1/notify"
else
  ENDPOINT="$BASE_URL"
fi

PAYLOAD="$(python3 -c 'import json,sys; print(json.dumps({"type":sys.argv[1],"message":sys.argv[2],"title":sys.argv[3]}))' "$EVENT_TYPE" "$MESSAGE" "$TITLE")"

if [[ -n "$TOKEN" ]]; then
  curl -fsS --max-time 2 -H "Content-Type: application/json" -H "Authorization: Bearer ${TOKEN}" -d "$PAYLOAD" "$ENDPOINT" >/dev/null || true
else
  curl -fsS --max-time 2 -H "Content-Type: application/json" -d "$PAYLOAD" "$ENDPOINT" >/dev/null || true
fi
