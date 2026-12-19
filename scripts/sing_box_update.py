#!/usr/bin/env python3
"""Throttled sing-box stable update checker and offline status reminder."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

BREW_API_URL = "https://formulae.brew.sh/api/formula/sing-box.json"
GITHUB_API_URL = "https://api.github.com/repos/SagerNet/sing-box/releases/latest"
VERSION_RE = re.compile(r"\b(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)\b")


def parse_semver(raw: str) -> tuple[int, ...] | None:
    if not raw:
        return None
    m = VERSION_RE.search(raw.strip().lstrip("v"))
    if not m:
        return None
    core = m.group(1).split("-", 1)[0]
    try:
        return tuple(int(part) for part in core.split("."))
    except ValueError:
        return None


def is_newer(latest: str, installed: str) -> bool:
    lt = parse_semver(latest)
    it = parse_semver(installed)
    if lt is None or it is None:
        return False
    # Only notify for stable newer releases.
    if "-" in latest:
        return False
    return lt > it


def get_installed_version() -> str | None:
    exe = shutil.which("sing-box")
    if not exe:
        return None
    try:
        res = subprocess.run([exe, "version"], capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if res.returncode != 0:
        return None
    first_line = (res.stdout or "").splitlines()[0] if res.stdout else ""
    m = VERSION_RE.search(first_line)
    return m.group(1) if m else None


def uses_homebrew() -> bool:
    if sys.platform != "darwin" or not shutil.which("brew"):
        return False
    exe = shutil.which("sing-box") or ""
    return exe.startswith("/opt/homebrew/") or exe.startswith("/usr/local/")


def fetch_latest_version(timeout: float = 4.0) -> tuple[str | None, str, str]:
    is_brew = uses_homebrew()
    url = BREW_API_URL if is_brew else GITHUB_API_URL
    source = "homebrew" if is_brew else "github"
    upgrade_cmd = (
        "brew upgrade sing-box && sing-run restart"
        if is_brew
        else "请按安装方式升级 sing-box 后执行 sing-run restart"
    )
    req = urllib.request.Request(url, headers={"User-Agent": "sing-run"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8", errors="replace"))
    except Exception:
        return None, source, upgrade_cmd

    if is_brew:
        latest = str((data.get("versions") or {}).get("stable") or "").strip()
    else:
        latest = str(data.get("tag_name") or "").strip().lstrip("v")
    if not parse_semver(latest):
        return None, source, upgrade_cmd
    return latest, source, upgrade_cmd


def read_cache(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def write_cache(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".sing-box-update.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass


def format_notice(installed: str, latest: str, upgrade_cmd: str) -> str:
    return f"  \033[2m提示: sing-box 可更新 ({installed} → {latest})，建议执行 {upgrade_cmd}\033[0m"


def cmd_check(args: argparse.Namespace) -> int:
    cache_path = Path(args.cache)
    installed = get_installed_version()
    if not installed:
        return 0

    now = int(time.time())
    cached = read_cache(cache_path)
    if cached and not args.force:
        checked_at = int(cached.get("checked_at") or 0)
        if cached.get("installed") == installed and (now - checked_at) < int(args.interval_hours * 3600):
            return 0

    latest, source, upgrade_cmd = fetch_latest_version(timeout=args.timeout)
    if not latest:
        return 0

    payload = {
        "checked_at": now,
        "installed": installed,
        "latest": latest,
        "source": source,
        "upgrade_cmd": upgrade_cmd,
    }
    write_cache(cache_path, payload)

    if args.notify and is_newer(latest, installed):
        print(format_notice(installed, latest, upgrade_cmd))
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    cached = read_cache(Path(args.cache))
    if not cached:
        return 0
    latest = str(cached.get("latest") or "")
    cached_installed = str(cached.get("installed") or "")
    if not latest or not is_newer(latest, cached_installed):
        return 0

    # Verify live installed version only when the cache suggests an upgrade exists.
    live_installed = get_installed_version() or cached_installed
    if not is_newer(latest, live_installed):
        return 0

    upgrade_cmd = str(cached.get("upgrade_cmd") or "brew upgrade sing-box && sing-run restart")
    print(format_notice(live_installed, latest, upgrade_cmd))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="sing-box update checker")
    sub = parser.add_subparsers(dest="command", required=True)

    p_check = sub.add_parser("check")
    p_check.add_argument("--cache", required=True)
    p_check.add_argument("--interval-hours", type=float, default=24.0)
    p_check.add_argument("--timeout", type=float, default=4.0)
    p_check.add_argument("--force", action="store_true")
    p_check.add_argument("--notify", action="store_true")
    p_check.set_defaults(func=cmd_check)

    p_status = sub.add_parser("status")
    p_status.add_argument("--cache", required=True)
    p_status.set_defaults(func=cmd_status)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
