#!/usr/bin/env python3
"""Store dates supplied by the user and format the source-list countdown."""

import argparse
from datetime import date, datetime, timedelta, timezone
import os
from pathlib import Path
import sys
import tempfile


BEIJING = timezone(timedelta(hours=8))


def save_date(path: Path, value: str) -> int:
    try:
        expires = date.fromisoformat(value)
    except ValueError:
        expires = None
    if expires is None or expires.isoformat() != value:
        print("错误: 请使用 YYYY-MM-DD 格式的有效日期。", file=sys.stderr)
        return 2

    try:
        path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
        fd, temporary = tempfile.mkstemp(prefix=".expiry-", dir=path.parent)
        try:
            with os.fdopen(fd, "w", encoding="ascii") as out:
                out.write(expires.isoformat() + "\n")
            os.replace(temporary, path)
        finally:
            Path(temporary).unlink(missing_ok=True)
    except OSError:
        print("错误: 无法保存订阅到期日期。", file=sys.stderr)
        return 1
    return 0


def summary(path: Path, today: date) -> str:
    try:
        expires = date.fromisoformat(path.read_text(encoding="ascii").strip())
    except (OSError, ValueError):
        return ""
    remaining = (expires - today).days
    if remaining < 0:
        return ""
    return f" · 到期 {expires.isoformat()} · 剩余 {remaining} 天"


def main() -> int:
    parser = argparse.ArgumentParser()
    operations = parser.add_subparsers(dest="operation", required=True)
    setter = operations.add_parser("set")
    setter.add_argument("path", type=Path)
    setter.add_argument("date")
    reader = operations.add_parser("summary")
    reader.add_argument("path", type=Path)
    args = parser.parse_args()
    if args.operation == "set":
        return save_date(args.path, args.date)

    print(summary(args.path, datetime.now(BEIJING).date()), end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
