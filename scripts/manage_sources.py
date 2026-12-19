#!/usr/bin/env python3
"""Safely inspect, add, and remove entries in sing-run's sources.sh."""

import argparse
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path

CODE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")
ARRAY_START_RE = re.compile(r"^([ \t]*(?:(?:typeset|local|export)[ \t]+-[a-zA-Z]+[ \t]+)?SING_RUN_SOURCE_DEFS=\()")


def zsh_single_quote(value: str) -> str:
    return "'" + value.replace("'", "'\\''") + "'"


def validate_code(code: str) -> str:
    if not CODE_RE.match(code):
        raise ValueError("命令标识只能包含字母、数字、下划线和连字符，且须以字母或数字开头")
    if code == "all":
        raise ValueError("'all' 是保留关键字，请换一个命令标识")
    return code


def validate_field(value: str, label: str) -> str:
    if "|" in value or "\n" in value or "\r" in value:
        raise ValueError(f"{label}不能包含 '|' 或换行符")
    return value.strip()


def find_array_span(text: str):
    """Return (start_idx, body_start_idx, close_idx) for SING_RUN_SOURCE_DEFS=(...)."""
    pos = 0
    for line in text.splitlines(keepends=True):
        m = ARRAY_START_RE.match(line)
        if m:
            start_idx = pos
            body_start = pos + m.end()
            # Scan forward for matching unquoted ')' outside comments.
            i = body_start
            quote = None
            in_comment = False
            while i < len(text):
                ch = text[i]
                if in_comment:
                    if ch == "\n":
                        in_comment = False
                    i += 1
                    continue
                if quote == "'":
                    if ch == "'":
                        quote = None
                    i += 1
                    continue
                if quote == '"':
                    if ch == "\\" and i + 1 < len(text):
                        i += 2
                        continue
                    if ch == '"':
                        quote = None
                    i += 1
                    continue
                # Outside quotes and comments
                if ch == "\\" and i + 1 < len(text):
                    i += 2
                    continue
                if ch == "#":
                    # In zsh, '#' starts a comment at start of word
                    prev = text[i - 1] if i > 0 else "\n"
                    if prev in " \t\r\n(":
                        in_comment = True
                        i += 1
                        continue
                if ch in ("'", '"'):
                    quote = ch
                    i += 1
                    continue
                if ch == ")":
                    return start_idx, body_start, i
                i += 1
            raise ValueError("SING_RUN_SOURCE_DEFS 数组缺少右括号 ')'")
        pos += len(line)
    return None


def parse_zsh_word(s: str, i: int):
    """Parse one zsh array word starting at i. Returns (value, end_idx)."""
    out = []
    n = len(s)
    quote = None
    while i < n:
        ch = s[i]
        if quote == "'":
            if ch == "'":
                quote = None
            else:
                out.append(ch)
            i += 1
            continue
        if quote == '"':
            if ch == "\\" and i + 1 < n and s[i + 1] in ('"', "\\", "$", "`", "\n"):
                if s[i + 1] != "\n":
                    out.append(s[i + 1])
                i += 2
                continue
            if ch == '"':
                quote = None
                i += 1
                continue
            out.append(ch)
            i += 1
            continue
        if ch in " \t\r\n":
            break
        if ch == "\\" and i + 1 < n:
            out.append(s[i + 1])
            i += 2
            continue
        if ch in ("'", '"'):
            quote = ch
            i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out), i


def parse_entries(body: str):
    """Return list of dicts: {raw_start, raw_end, name, code, url}."""
    entries = []
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if ch in " \t\r\n":
            i += 1
            continue
        if ch == "#":
            nl = body.find("\n", i)
            i = n if nl == -1 else nl + 1
            continue
        raw_start = i
        value, raw_end = parse_zsh_word(body, i)
        parts = value.split("|")
        name = parts[0].strip() if len(parts) >= 1 else ""
        code = parts[1].replace(" ", "").replace("\t", "") if len(parts) >= 2 else ""
        url = parts[2].strip() if len(parts) >= 3 else ""
        entries.append(
            {
                "raw_start": raw_start,
                "raw_end": raw_end,
                "name": name,
                "code": code,
                "url": url,
            }
        )
        i = raw_end
    return entries


def remove_entry_from_body(body: str, entry: dict) -> str:
    start = entry["raw_start"]
    end = entry["raw_end"]
    line_start = body.rfind("\n", 0, start) + 1
    line_end = body.find("\n", end)
    has_nl = line_end != -1
    if not has_nl:
        line_end = len(body)

    before = body[line_start:start]
    after = body[end:line_end]

    # Drop the entire line if only whitespace (and optional trailing comment) surrounds it.
    if before.strip() == "" and after.strip() == "":
        cut_end = line_end + 1 if has_nl else line_end
        return body[:line_start] + body[cut_end:]
    if before.strip() == "" and after.lstrip().startswith("#"):
        cut_end = line_end + 1 if has_nl else line_end
        return body[:line_start] + body[cut_end:]

    # Otherwise remove just the element and collapse adjacent horizontal whitespace.
    left = body[:start].rstrip(" \t")
    right = body[end:].lstrip(" \t")
    if left and right and left[-1] != "\n" and right[0] != "\n":
        return left + " " + right
    return left + right


def atomic_write(path: Path, content: str, default_mode: int = 0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    mode = default_mode
    if path.exists():
        mode = stat.S_IMODE(path.stat().st_mode)
    fd, tmp_name = tempfile.mkstemp(prefix=".sources.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def format_entry(name: str, code: str, url: str) -> str:
    if url:
        raw = f"{name} | {code} | {url}"
    else:
        raw = f"{name} | {code} |"
    return zsh_single_quote(raw)


def init_sources_text(entry_literal: str) -> str:
    return (
        "#!/bin/zsh\n"
        "# sing-run 代理源配置 (由 sing-run add-source 创建)\n\n"
        "SING_RUN_SOURCE_DEFS=(\n"
        f"  {entry_literal}\n"
        ")\n\n"
        'SING_RUN_NODE_FILTER_PATTERN="剩余流量|下次重置|套餐到期|用户群|使用说明"\n'
    )


def cmd_list(args):
    path = Path(args.file)
    if not path.exists():
        print("[]")
        return 0
    text = path.read_text(encoding="utf-8")
    span = find_array_span(text)
    if span is None:
        print("[]")
        return 0
    _, body_start, close_idx = span
    entries = parse_entries(text[body_start:close_idx])
    out = [{"name": e["name"], "code": e["code"], "url": e["url"]} for e in entries if e["code"]]
    print(json.dumps(out, ensure_ascii=False))
    return 0


def cmd_add(args):
    code = validate_code(args.code)
    name = validate_field(args.name or code, "备注名")
    url = validate_field(args.url or "", "订阅 URL / 内容")
    entry_literal = format_entry(name, code, url)

    path = Path(args.file)
    if not path.exists():
        atomic_write(path, init_sources_text(entry_literal), default_mode=0o600)
        return 0

    text = path.read_text(encoding="utf-8")
    span = find_array_span(text)
    if span is None:
        sep = "\n" if text.endswith("\n") else "\n\n"
        new_text = (
            text
            + sep
            + "SING_RUN_SOURCE_DEFS=(\n"
            + f"  {entry_literal}\n"
            + ")\n"
        )
        atomic_write(path, new_text)
        return 0

    _, body_start, close_idx = span
    body = text[body_start:close_idx]
    entries = parse_entries(body)
    existing = next((e for e in entries if e["code"] == code), None)

    if existing is not None:
        if not args.replace:
            print(f"错误: 源 '{code}' 已存在于 {path}（加 --force 可覆盖）", file=sys.stderr)
            return 2
        new_body = body[: existing["raw_start"]] + entry_literal + body[existing["raw_end"] :]
    else:
        if body.strip() == "":
            new_body = f"\n  {entry_literal}\n"
        elif body.endswith("\n"):
            new_body = body + f"  {entry_literal}\n"
        else:
            new_body = body + f"\n  {entry_literal}\n"

    new_text = text[:body_start] + new_body + text[close_idx:]
    atomic_write(path, new_text)
    return 0


def cmd_remove(args):
    code = validate_code(args.code)
    path = Path(args.file)
    if not path.exists():
        print(f"错误: 未找到源配置文件 {path}", file=sys.stderr)
        return 1

    text = path.read_text(encoding="utf-8")
    span = find_array_span(text)
    if span is None:
        print(f"错误: 未在 {path} 中找到源 '{code}'", file=sys.stderr)
        return 1

    _, body_start, close_idx = span
    body = text[body_start:close_idx]
    entries = parse_entries(body)
    matches = [e for e in entries if e["code"] == code]
    if not matches:
        print(f"错误: 未在 {path} 中找到源 '{code}'", file=sys.stderr)
        return 1

    # Remove from end to start so earlier offsets remain valid.
    new_body = body
    for entry in reversed(matches):
        new_body = remove_entry_from_body(new_body, entry)

    new_text = text[:body_start] + new_body + text[close_idx:]
    atomic_write(path, new_text)
    return 0


def main():
    parser = argparse.ArgumentParser(description="Manage entries in sing-run sources.sh")
    sub = parser.add_subparsers(dest="command", required=True)

    p_list = sub.add_parser("list")
    p_list.add_argument("--file", required=True)
    p_list.set_defaults(func=cmd_list)

    p_add = sub.add_parser("add")
    p_add.add_argument("--file", required=True)
    p_add.add_argument("--code", required=True)
    p_add.add_argument("--name", default="")
    p_add.add_argument("--url", default="")
    p_add.add_argument("--replace", action="store_true")
    p_add.set_defaults(func=cmd_add)

    p_rm = sub.add_parser("remove")
    p_rm.add_argument("--file", required=True)
    p_rm.add_argument("--code", required=True)
    p_rm.set_defaults(func=cmd_remove)

    args = parser.parse_args()
    try:
        sys.exit(args.func(args))
    except ValueError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
