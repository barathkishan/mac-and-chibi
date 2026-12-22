#!/usr/bin/env python3
"""Stdlib-only CLI helper to notify the Mac & Chibi companion webhook."""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_WEBHOOK_URL = "http://127.0.0.1:8788"
DEFAULT_EVENT_PATH = "/v1/notify"


def _resolve_endpoint(raw_url: str) -> str:
    trimmed = raw_url.strip()
    if not trimmed:
        trimmed = DEFAULT_WEBHOOK_URL
    parsed = urllib.parse.urlsplit(trimmed)
    if not parsed.scheme:
        parsed = urllib.parse.urlsplit(f"http://{trimmed}")
    path = parsed.path if parsed.path and parsed.path != "/" else DEFAULT_EVENT_PATH
    return urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, path, parsed.query, ""))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Send an ambient event notification to Mac & Chibi's webhook listener."
    )
    parser.add_argument(
        "--url",
        default=os.getenv("MAC_CHIBI_WEBHOOK_URL", DEFAULT_WEBHOOK_URL),
        help="Mac companion webhook base URL or endpoint (env: MAC_CHIBI_WEBHOOK_URL)",
    )
    parser.add_argument(
        "--token",
        default=os.getenv("MAC_CHIBI_WEBHOOK_TOKEN", ""),
        help="Optional Bearer auth token (env: MAC_CHIBI_WEBHOOK_TOKEN)",
    )
    parser.add_argument(
        "--type",
        dest="event_type",
        default="agent_done",
        help="Event type, e.g. build_success, build_failed, agent_done, agent_waiting",
    )
    parser.add_argument(
        "--title",
        default="",
        help="Optional short notification title",
    )
    parser.add_argument(
        "--message",
        default="",
        help="Optional short notification message",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=2.5,
        help="HTTP request timeout in seconds (default: 2.5)",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Exit non-zero if the Mac companion webhook is unreachable or returns an error",
    )
    return parser


def send_notification(
    endpoint: str,
    event_type: str,
    title: str,
    message: str,
    token: str = "",
    timeout: float = 2.5,
) -> tuple[bool, str]:
    payload = {
        "type": event_type,
        "title": title,
        "message": message,
    }
    data = json.dumps(payload).encode("utf-8")
    headers = {"Content-Type": "application/json"}
    clean_token = token.strip()
    if clean_token:
        headers["Authorization"] = f"Bearer {clean_token}"

    request = urllib.request.Request(endpoint, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status = getattr(response, "status", 200)
            if 200 <= status < 300:
                return True, f"Sent {event_type} ({status})"
            return False, f"Webhook returned HTTP {status}"
    except urllib.error.HTTPError as exc:
        return False, f"Webhook returned HTTP {exc.code}: {exc.reason}"
    except urllib.error.URLError as exc:
        return False, f"Mac companion unreachable: {exc.reason}"
    except OSError as exc:
        return False, f"Network error: {exc}"


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    endpoint = _resolve_endpoint(args.url)
    ok, detail = send_notification(
        endpoint=endpoint,
        event_type=args.event_type,
        title=args.title,
        message=args.message,
        token=args.token,
        timeout=args.timeout,
    )
    if ok:
        return 0

    print(f"notify_mac: {detail}", file=sys.stderr)
    return 1 if args.strict else 0


if __name__ == "__main__":
    raise SystemExit(main())
