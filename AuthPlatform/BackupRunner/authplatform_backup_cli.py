#!/usr/bin/env python3
"""Operator CLI for the AuthPlatform one-time backup runner."""
import argparse
import getpass
import json
import re
import sys
import urllib.error
import urllib.request

RUNNER_URL = "https://authplatform-backup-runner.onrender.com"
TIMEOUT_SECONDS = 20


class RunnerError(Exception):
    pass


def request_json(path, token=None, method="GET", totp_code=None):
    if path not in ("/health", "/status", "/verify", "/run"):
        raise RunnerError("Unsupported runner endpoint.")
    headers = {"Accept": "application/json", "Cache-Control": "no-store"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if totp_code is not None:
        headers["X-Authy-TOTP"] = totp_code
    data = b"" if method == "POST" else None
    req = urllib.request.Request(
        RUNNER_URL + path, data=data, headers=headers, method=method
    )
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as response:
            raw, status = response.read(), response.status
    except urllib.error.HTTPError as exc:
        status, raw = exc.code, exc.read()
    except Exception as exc:
        raise RunnerError(
            "Runner request failed (" + type(exc).__name__ + ")."
        ) from None
    try:
        payload = json.loads(raw.decode("utf-8"))
    except Exception:
        payload = {}
    return status, payload if isinstance(payload, dict) else {}


def read_bearer_token():
    token = getpass.getpass("Backup runner bearer token: ").strip()
    if len(token) < 32:
        raise RunnerError("Bearer token is missing or too short.")
    return token


def preflight(token):
    code, result = request_json("/verify", token=token)
    if (
        code != 200
        or result.get("status") != "ok"
        or result.get("postgresql") != "connected"
        or result.get("dropbox") != "authenticated_folder_read"
        or result.get("read_only") is not True
        or result.get("backup_started") is not False
    ):
        raise RunnerError(
            "Read-only PostgreSQL/Dropbox preflight failed; no backup was started."
        )
    status_code, state = request_json("/status", token=token)
    if status_code != 200:
        raise RunnerError("Could not read runner status.")
    print("Read-only PostgreSQL and Dropbox preflight passed.")
    print("Runner state: " + str(state.get("status", "unknown")))
    return state.get("status")


def trigger(token, code):
    status, result = request_json(
        "/run", token=token, method="POST", totp_code=code
    )
    if status != 202 or result.get("status") != "accepted":
        raise RunnerError("Runner rejected the trigger (HTTP " + str(status) + ").")
    print("Runner accepted the one-time request.")
    print("Use 'authplatform-backup status' to inspect execution state.")


def command_preflight(_args):
    preflight(read_bearer_token())


def command_run(args):
    if not args.confirm_production_export:
        raise RunnerError(
            "Production export blocked. Supply --confirm-production-export only when intended."
        )
    token = read_bearer_token()
    if preflight(token) != "idle":
        raise RunnerError("Runner is not idle; refusing to send a trigger.")
    code = getpass.getpass(
        "Current six-digit Microsoft Authenticator code: "
    ).strip()
    if not re.fullmatch(r"[0-9]{6}", code):
        raise RunnerError("Authenticator code must contain exactly six digits.")
    trigger(token, code)


def command_status(_args):
    status, result = request_json("/status")
    if status != 200:
        raise RunnerError(
            "Could not read runner status (HTTP " + str(status) + ")."
        )
    print("Runner state: " + str(result.get("status", "unknown")))
    print("This endpoint does not expose archive metadata or prove a restore.")


def build_parser():
    parser = argparse.ArgumentParser(
        prog="authplatform-backup",
        description="Safely operate the AuthPlatform one-time encrypted backup runner.",
    )
    commands = parser.add_subparsers(dest="command", required=True)
    preflight_parser = commands.add_parser(
        "preflight", help="Run read-only integration checks."
    )
    preflight_parser.set_defaults(func=command_preflight)
    run_parser = commands.add_parser(
        "run", help="Trigger the one-time production export."
    )
    run_parser.add_argument(
        "--confirm-production-export",
        action="store_true",
        help="Explicitly authorize sending the one-time production backup trigger.",
    )
    run_parser.set_defaults(func=command_run)
    status_parser = commands.add_parser(
        "status", help="Read the runner execution state."
    )
    status_parser.set_defaults(func=command_status)
    return parser


def main(argv=None):
    args = build_parser().parse_args(argv)
    try:
        args.func(args)
    except RunnerError as exc:
        print("ERROR: " + str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
