"""Manage the local binary rule sets used by sing-run templates."""
import argparse
import contextlib
import datetime
import fcntl
import filecmp
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import ruleset_schedule as schedule


def library(filename, name, source="SagerNet", url=None):
    kind = filename.split("-", 1)[0]
    if url is None:
        url = f"https://fastly.jsdelivr.net/gh/SagerNet/sing-{kind}@rule-set/{filename}"
    return filename, (kind, name, source, url)


LIBRARIES = dict([
    library("geosite-category-ads-all.srs", "广告"),
    library("geosite-google.srs", "Google"),
    library("geosite-openai.srs", "OpenAI"),
    library("geosite-anthropic.srs", "Anthropic"),
    library("geosite-cn.srs", "大陆域名"),
    library("geosite-cn-supplement.srs", "大陆补充域名", "MetaCubeX",
            "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geosite/cn.srs"),
    library("geoip-cn.srs", "大陆 IP"),
])


def present(path):
    try:
        return path.is_file() and path.stat().st_size > 0
    except FileNotFoundError:
        return False


def timestamp():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def read_state(directory):
    try:
        return json.loads((directory / "state.json").read_text())
    except FileNotFoundError:
        return {}


def save_state(directory, state):
    schedule.atomic_write(directory / "state.json", json.dumps(state, ensure_ascii=False).encode())


def refresh_file(destination, url, timeout):
    fd, temporary = tempfile.mkstemp(dir=destination.parent, prefix=".download-")
    os.close(fd)
    staged = Path(temporary)
    try:
        fetched = subprocess.run(["curl", "-fsL", "--connect-timeout", "10", "--max-time",
                                  str(timeout), "-o", str(staged), url])
        if fetched.returncode:
            raise ValueError(f"下载失败 (curl {fetched.returncode})")
        valid = subprocess.run(["sing-box", "rule-set", "decompile", "-o", os.devnull, str(staged)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if valid.returncode:
            raise ValueError("SRS 校验失败")
        if present(destination) and filecmp.cmp(str(staged), destination, shallow=False):
            return False
        os.replace(staged, destination)
    finally:
        staged.unlink(missing_ok=True)
    return True


@contextlib.contextmanager
def update_lock(directory, wait):
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / ".update.lock").open("a") as lock:
        deadline = time.monotonic() + wait
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise TimeoutError("已有规则库更新正在运行")
                time.sleep(0.1)
        yield


def update(directory, files, *, missing_only=False, timeout=30):
    try:
        with update_lock(directory, min(8, timeout) if missing_only else 0):
            # A killed process may leave an unpublished download in this directory.
            for staged in directory.glob(".download-*"):
                staged.unlink(missing_ok=True)
            state = read_state(directory)
            if not missing_only:
                state["batch"] = f"{timestamp()} 开始，尚无完成记录"
                save_state(directory, state)
            failed = 0
            for filename in files:
                dest = directory / filename
                if missing_only and present(dest):
                    continue
                record = state.setdefault("files", {}).setdefault(filename, {})
                try:
                    changed = refresh_file(dest, LIBRARIES[filename][3], timeout)
                    message = "已更新" if changed else "内容未变"
                    if changed:
                        record["changed"] = timestamp()
                except (OSError, ValueError) as exc:
                    failed += 1
                    fallback = "沿用旧库" if present(dest) else "本地无库"
                    message = f"失败，{fallback}（{exc}）"
                record.update(checked=timestamp(), result=message,
                              file_mtime_ns=dest.stat().st_mtime_ns if present(dest) else None)
                save_state(directory, state)
                print(f"{filename}  {message}", flush=True)
            if not missing_only:
                state["batch"] = f"{timestamp()} 共 {len(files)} 个库，失败 {failed} 个"
                save_state(directory, state)
                print(state["batch"])
            return int(bool(failed))
    except TimeoutError as exc:
        if missing_only and all(present(directory / f) for f in files):
            return 0
        print(exc, file=sys.stderr)
        return 1


def status(directory):
    state = read_state(directory)
    print("定时更新  " + schedule.status())
    print("最近批量更新  " + state.get("batch", "暂无记录"))
    for filename, (kind, name, source, _) in LIBRARIES.items():
        record = state.get("files", {}).get(filename, {})
        path = directory / filename
        cached = present(path)
        disk = "已缓存" if cached else "缺失或为空"
        changed = record.get("changed")
        if cached and record and path.stat().st_mtime_ns != record.get("file_mtime_ns"):
            disk += "，文件在上次记录后已变化"
            changed = None
        category = "域名" if kind == "geosite" else "IP"
        print(f"{category}  {source} · {name}  {filename}  {disk}")
        details = []
        if record.get("checked"):
            details.append(f"最近检查 {record['checked']}")
        if record.get("result"):
            details.append(record["result"])
        if changed:
            details.append(f"上次内容变更 {changed}")
        print("  " + " · ".join(details or ["暂无检查记录"]))
    return 0


def normalize(target):
    try:
        address = ipaddress.ip_address(target)
        if "%" not in target:
            return "geoip", str(address)
    except ValueError:
        pass
    domain = target[:-1] if target.endswith(".") else target
    try:
        domain = domain.encode("idna").decode("ascii").lower()
    except UnicodeError:
        domain = ""
    labels = domain.split(".")
    if (len(domain) > 253 or re.fullmatch(r"[0-9.]+", domain)
            or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", s) for s in labels)):
        raise ValueError("请输入单个有效的域名、IPv4 或 IPv6 地址")
    return "geosite", domain


def match(directory, target):
    kind, value = normalize(target)
    files = [f for f, info in LIBRARIES.items() if info[0] == kind]
    checked = hits = 0
    print(f"查询  {value}  ({'域名' if kind == 'geosite' else 'IP'})")
    for filename in files:
        path = directory / filename
        if not present(path):
            print(f"{filename}  缺失或为空")
            continue
        result = subprocess.run(["sing-box", "rule-set", "match", "-f", "binary", str(path), value],
                                capture_output=True, text=True)
        lines = (result.stderr + "\n" + result.stdout).strip().splitlines()
        if result.returncode:
            reason = next(iter(lines), f"退出码 {result.returncode}")
            print(f"{filename}  匹配器失败：{reason[:200]}")
            continue
        if any(not re.match(r"^match rules\.\[\d+\]:", s) for s in lines):
            print(f"{filename}  无法识别匹配器输出，请检查 sing-box 版本")
            continue
        checked += 1
        if lines:
            hits += 1
            _, name, source, _ = LIBRARIES[filename]
            print(f"命中  {source} · {name}  {filename}")
    print(f"已检查 {checked}/{len(files)} 个库，命中 {hits} 个")
    if checked != len(files):
        print("结果不完整")
        return 2
    if not hits:
        print("全部未命中")
        return 1
    return 0


def main():
    parser = argparse.ArgumentParser(prog="sing-run ruleset")
    parser.add_argument("--directory", type=Path, default=Path.home() / ".sing-run/rulesets",
                        help=argparse.SUPPRESS)
    commands = parser.add_subparsers(dest="command", metavar="{status,update,match,auto}")
    commands.add_parser("status", help="查看本地库及定时状态")
    commands.add_parser("update", help="一键更新全部域名和 IP 库")
    commands.add_parser("match", help="离线匹配域名或 IP").add_argument("target")
    auto = commands.add_parser("auto", help="管理每日自动更新").add_subparsers(dest="action", required=True)
    auto.add_parser("on").add_argument("--at", default="10:00", metavar="HH:MM")
    auto.add_parser("off")
    ensure = commands.add_parser("ensure")
    ensure.add_argument("--timeout", type=int, default=30)
    ensure.add_argument("files", choices=LIBRARIES, nargs="+")
    args = parser.parse_args()
    if args.command == "update":
        return update(args.directory, list(LIBRARIES))
    if args.command == "ensure":
        return update(args.directory, args.files, missing_only=True, timeout=args.timeout)
    if args.command == "auto":
        return schedule.configure(args.action, getattr(args, "at", None), args.directory)
    if args.command == "match":
        return match(args.directory, args.target)
    return status(args.directory)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"规则库错误：{error}", file=sys.stderr)
        sys.exit(2)
