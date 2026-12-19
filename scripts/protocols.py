#!/usr/bin/env python3
"""Single source of truth for proxy protocol support in sing-run.

To add a new protocol, register a ProtocolSpec in PROTOCOLS below.
No edits are needed in sing-run-source.sh, sing-run-region.sh,
sing-run-template.sh, or parse_uri_subscription.py.
"""

from __future__ import annotations

import base64
from dataclasses import dataclass
import json
from pathlib import Path
import re
import subprocess
import sys
from typing import Any, Callable
from urllib.parse import parse_qs, unquote, urlparse


@dataclass(frozen=True)
class ProtocolSpec:
    name: str
    is_valid: Callable[[dict[str, Any]], bool]
    normalize_proxy: Callable[[dict[str, Any]], dict[str, Any]]
    build_opts: Callable[[dict[str, Any]], dict[str, Any]]
    build_outbound: Callable[[dict[str, Any]], dict[str, Any]]
    uri_scheme: str | None = None
    parse_uri: Callable[[str], dict[str, Any] | None] | None = None


def _as_bool(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return str(value).strip().lower() in ("1", "true", "yes")


def _as_str(value: Any, default: str = "") -> str:
    if value is None:
        return default
    return str(value)


def _as_int(value: Any, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _b64_decode_text(raw: str) -> str:
    compact = "".join(raw.split())
    padded = compact + "=" * (-len(compact) % 4)
    return base64.b64decode(padded).decode("utf-8", errors="replace")


# =============================================================================
# VMess
# =============================================================================


def _vmess_parse_uri(line: str) -> dict[str, Any] | None:
    try:
        node = json.loads(_b64_decode_text(line[len("vmess://") :]))
    except Exception:
        return None
    server = _as_str(node.get("add"))
    port = _as_int(node.get("port"), 0)
    uuid = _as_str(node.get("id"))
    if not server or not port or not uuid:
        return None
    proxy: dict[str, Any] = {
        "name": _as_str(node.get("ps"), "Unknown"),
        "type": "vmess",
        "server": server,
        "port": port,
        "uuid": uuid,
        "alterId": _as_int(node.get("aid"), 0),
        "cipher": "auto",
        "network": _as_str(node.get("net"), "tcp") or "tcp",
    }
    tls_val = _as_str(node.get("tls"))
    if tls_val and tls_val.lower() not in ("", "null", "false", "none", "0"):
        proxy["tls"] = True
    return proxy


def _vmess_normalize(item: dict[str, Any]) -> dict[str, Any]:
    proxy: dict[str, Any] = {
        "name": _as_str(item.get("name"), "Unknown"),
        "type": "vmess",
        "server": _as_str(item.get("server")),
        "port": item.get("port"),
        "uuid": _as_str(item.get("uuid")),
        "alterId": _as_int(item.get("alterId"), 0),
        "cipher": _as_str(item.get("cipher"), "auto") or "auto",
        "network": _as_str(item.get("network"), "tcp") or "tcp",
    }
    if _as_bool(item.get("tls")):
        proxy["tls"] = True
    return proxy


def _vmess_outbound(node: dict[str, Any]) -> dict[str, Any]:
    return {
        "type": "vmess",
        "tag": "proxy",
        "server": node["server"],
        "server_port": _as_int(node["port"]),
        "uuid": _as_str(node.get("uuid")),
        "security": "auto",
        "alter_id": _as_int(node.get("alter_id"), 0),
        "domain_resolver": "direct-dns",
    }


# =============================================================================
# Shadowsocks (ss)
# =============================================================================


def _ss_normalize(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "name": _as_str(item.get("name"), "Unknown"),
        "type": "ss",
        "server": _as_str(item.get("server")),
        "port": item.get("port"),
        "cipher": _as_str(item.get("cipher"), "aes-256-gcm") or "aes-256-gcm",
        "password": _as_str(item.get("password")),
    }


def _ss_outbound(node: dict[str, Any]) -> dict[str, Any]:
    return {
        "type": "shadowsocks",
        "tag": "proxy",
        "server": node["server"],
        "server_port": _as_int(node["port"]),
        "method": _as_str(node.get("cipher")) or "aes-256-gcm",
        "password": _as_str(node.get("password")),
        "domain_resolver": "direct-dns",
    }


# =============================================================================
# VLESS (TLS / Reality / Vision flow)
# =============================================================================


def _vless_parse_uri(line: str) -> dict[str, Any] | None:
    parsed = urlparse(line)
    if not parsed.hostname or not parsed.port or not parsed.username:
        return None
    qs = {key: values[0] for key, values in parse_qs(parsed.query).items()}
    name = unquote(parsed.fragment) if parsed.fragment else "Unknown"
    security = qs.get("security", "none") or "none"

    proxy: dict[str, Any] = {
        "name": name,
        "type": "vless",
        "server": parsed.hostname,
        "port": parsed.port,
        "uuid": parsed.username,
        "network": qs.get("type", "tcp") or "tcp",
    }
    if qs.get("flow"):
        proxy["flow"] = qs["flow"]
    if security in ("tls", "reality"):
        proxy["tls"] = True
    if qs.get("sni"):
        proxy["servername"] = qs["sni"]
    if qs.get("fp"):
        proxy["client-fingerprint"] = qs["fp"]
    if security == "reality":
        proxy["reality-opts"] = {
            "public-key": _as_str(qs.get("pbk", "")),
            "short-id": _as_str(qs.get("sid", "")),
        }
    return proxy


def _vless_normalize(item: dict[str, Any]) -> dict[str, Any]:
    proxy: dict[str, Any] = {
        "name": _as_str(item.get("name"), "Unknown"),
        "type": "vless",
        "server": _as_str(item.get("server")),
        "port": item.get("port"),
        "uuid": _as_str(item.get("uuid")),
        "network": _as_str(item.get("network"), "tcp") or "tcp",
    }
    if item.get("flow"):
        proxy["flow"] = _as_str(item.get("flow"))
    if _as_bool(item.get("tls")):
        proxy["tls"] = True
    sni = item.get("servername") or item.get("sni")
    if sni:
        proxy["servername"] = _as_str(sni)
    fp = item.get("client-fingerprint") or item.get("fp")
    if fp:
        proxy["client-fingerprint"] = _as_str(fp)
    reality = item.get("reality-opts")
    if isinstance(reality, dict):
        proxy["reality-opts"] = {
            "public-key": _as_str(reality.get("public-key", "")),
            "short-id": _as_str(reality.get("short-id", "")),
        }
    return proxy


def _vless_opts(item: dict[str, Any]) -> dict[str, Any]:
    reality = item.get("reality-opts")
    if reality:
        security = "reality"
    elif _as_bool(item.get("tls")):
        security = "tls"
    else:
        security = "none"
    reality_dict = reality if isinstance(reality, dict) else {}
    return {
        "flow": _as_str(item.get("flow")),
        "network": _as_str(item.get("network"), "tcp") or "tcp",
        "security": security,
        "sni": _as_str(item.get("servername") or item.get("sni")),
        "fp": _as_str(item.get("client-fingerprint") or item.get("fp")),
        "pbk": _as_str(reality_dict.get("public-key")),
        "sid": _as_str(reality_dict.get("short-id")),
    }


def _vless_outbound(node: dict[str, Any]) -> dict[str, Any]:
    opts = node.get("opts") if isinstance(node.get("opts"), dict) else {}
    out: dict[str, Any] = {
        "type": "vless",
        "tag": "proxy",
        "server": node["server"],
        "server_port": _as_int(node["port"]),
        "uuid": _as_str(node.get("uuid")),
        "domain_resolver": "direct-dns",
    }
    flow = _as_str(opts.get("flow"))
    if flow:
        out["flow"] = flow
    security = _as_str(opts.get("security"))
    if security in ("reality", "tls"):
        tls_cfg: dict[str, Any] = {
            "enabled": True,
            "server_name": _as_str(opts.get("sni")),
        }
        fp = _as_str(opts.get("fp"))
        if fp:
            tls_cfg["utls"] = {"enabled": True, "fingerprint": fp}
        if security == "reality":
            tls_cfg["reality"] = {
                "enabled": True,
                "public_key": _as_str(opts.get("pbk")),
                "short_id": _as_str(opts.get("sid")),
            }
        out["tls"] = tls_cfg
    return out


# =============================================================================
# Trojan (TLS / SNI / skip-cert-verify)
# =============================================================================


def _trojan_parse_uri(line: str) -> dict[str, Any] | None:
    parsed = urlparse(line)
    if not parsed.hostname or not parsed.port or not parsed.username:
        return None
    qs = {key: values[0] for key, values in parse_qs(parsed.query).items()}
    name = unquote(parsed.fragment) if parsed.fragment else "Unknown"
    proxy: dict[str, Any] = {
        "name": name,
        "type": "trojan",
        "server": parsed.hostname,
        "port": parsed.port,
        "password": unquote(parsed.username),
    }
    sni = qs.get("sni") or qs.get("peer") or ""
    if sni:
        proxy["sni"] = sni
    if _as_bool(qs.get("allowInsecure")):
        proxy["skip-cert-verify"] = True
    return proxy


def _trojan_normalize(item: dict[str, Any]) -> dict[str, Any]:
    proxy: dict[str, Any] = {
        "name": _as_str(item.get("name"), "Unknown"),
        "type": "trojan",
        "server": _as_str(item.get("server")),
        "port": item.get("port"),
        "password": _as_str(item.get("password")),
    }
    sni = item.get("sni") or item.get("servername")
    if sni:
        proxy["sni"] = _as_str(sni)
    if _as_bool(item.get("skip-cert-verify")):
        proxy["skip-cert-verify"] = True
    return proxy


def _trojan_opts(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "sni": _as_str(item.get("sni") or item.get("servername")),
        "skip_cert_verify": _as_bool(item.get("skip-cert-verify")),
    }


def _trojan_outbound(node: dict[str, Any]) -> dict[str, Any]:
    opts = node.get("opts") if isinstance(node.get("opts"), dict) else {}
    tls_cfg: dict[str, Any] = {"enabled": True}
    sni = _as_str(opts.get("sni"))
    if sni:
        tls_cfg["server_name"] = sni
    if _as_bool(opts.get("skip_cert_verify")):
        tls_cfg["insecure"] = True
    return {
        "type": "trojan",
        "tag": "proxy",
        "server": node["server"],
        "server_port": _as_int(node["port"]),
        "password": _as_str(node.get("password")),
        "domain_resolver": "direct-dns",
        "tls": tls_cfg,
    }


# =============================================================================
# Protocol Registry (single source of truth)
# =============================================================================

PROTOCOLS: dict[str, ProtocolSpec] = {
    "vmess": ProtocolSpec(
        name="vmess",
        is_valid=lambda p: bool(p.get("uuid")),
        normalize_proxy=_vmess_normalize,
        build_opts=lambda _: {},
        build_outbound=_vmess_outbound,
        uri_scheme="vmess://",
        parse_uri=_vmess_parse_uri,
    ),
    "ss": ProtocolSpec(
        name="ss",
        is_valid=lambda p: bool(p.get("password")),
        normalize_proxy=_ss_normalize,
        build_opts=lambda _: {},
        build_outbound=_ss_outbound,
    ),
    "vless": ProtocolSpec(
        name="vless",
        is_valid=lambda p: bool(p.get("uuid")),
        normalize_proxy=_vless_normalize,
        build_opts=_vless_opts,
        build_outbound=_vless_outbound,
        uri_scheme="vless://",
        parse_uri=_vless_parse_uri,
    ),
    "trojan": ProtocolSpec(
        name="trojan",
        is_valid=lambda p: bool(p.get("password")),
        normalize_proxy=_trojan_normalize,
        build_opts=_trojan_opts,
        build_outbound=_trojan_outbound,
        uri_scheme="trojan://",
        parse_uri=_trojan_parse_uri,
    ),
}


def _uri_specs() -> list[ProtocolSpec]:
    return [spec for spec in PROTOCOLS.values() if spec.uri_scheme and spec.parse_uri]


def _has_supported_uri(text: str) -> bool:
    return any(spec.uri_scheme in text for spec in _uri_specs() if spec.uri_scheme)


def _format_yaml_scalar(value: Any) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    return json.dumps(str(value), ensure_ascii=False)


def _write_proxies_yaml(proxies: list[dict[str, Any]], output_path: Path) -> None:
    with output_path.open("w", encoding="utf-8") as out:
        out.write("proxies:\n")
        for proxy in proxies:
            first = True
            for key, value in proxy.items():
                if value is None:
                    continue
                prefix = "  - " if first else "    "
                first = False
                if isinstance(value, dict):
                    out.write(f"{prefix}{key}:\n")
                    for sub_key, sub_val in value.items():
                        out.write(f"      {sub_key}: {_format_yaml_scalar(sub_val)}\n")
                else:
                    # Quote name/password/sni/short-id/public-key safely; keep plain tokens tidy.
                    if key in ("type", "server", "port", "uuid", "alterId", "cipher", "network", "tls", "flow", "skip-cert-verify"):
                        if isinstance(value, str) and re.fullmatch(r"[A-Za-z0-9._:/-]+", value):
                            out.write(f"{prefix}{key}: {value}\n")
                            continue
                    out.write(f"{prefix}{key}: {_format_yaml_scalar(value)}\n")


def _load_proxies_from_yaml(path: Path) -> list[dict[str, Any]]:
    res = subprocess.run(
        ["yq", "e", "-o=json", ".proxies // []", str(path)],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or "yq 读取 YAML 失败")
    data = json.loads(res.stdout or "[]")
    return [item for item in data if isinstance(item, dict)] if isinstance(data, list) else []


def _is_valid_proxy(item: dict[str, Any]) -> ProtocolSpec | None:
    spec = PROTOCOLS.get(_as_str(item.get("type")))
    if spec and spec.is_valid(item):
        return spec
    return None


# =============================================================================
# CLI subcommands
# =============================================================================


def cmd_parse_uri(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"用法: {sys.argv[0]} parse-uri <raw-subscription> <output-yaml>", file=sys.stderr)
        return 2

    original = Path(argv[0]).read_text(encoding="utf-8", errors="replace")
    stripped = original.strip()
    raw = stripped
    try:
        decoded = _b64_decode_text(stripped)
        if _has_supported_uri(decoded):
            raw = decoded
    except Exception:
        pass

    if raw != stripped and _has_supported_uri(raw):
        print("已解码 base64 内容", file=sys.stderr)

    specs = _uri_specs()
    matched_by_scheme: dict[str, list[str]] = {s.name: [] for s in specs}
    for line in raw.splitlines():
        line = line.strip()
        if not line:
            continue
        for spec in specs:
            if spec.uri_scheme and line.startswith(spec.uri_scheme):
                matched_by_scheme[spec.name].append(line)
                break

    if not any(matched_by_scheme.values()):
        supported = "、".join(spec.uri_scheme for spec in specs if spec.uri_scheme)
        print(f"错误: 未找到 {supported} 链接", file=sys.stderr)
        return 1

    proxies: list[dict[str, Any]] = []
    errors = 0
    for spec in specs:
        assert spec.parse_uri is not None
        for line in matched_by_scheme[spec.name]:
            parsed = spec.parse_uri(line)
            if parsed is not None:
                proxies.append(parsed)
            else:
                errors += 1

    _write_proxies_yaml(proxies, Path(argv[1]))
    if errors > 0:
        print(f"跳过 {errors} 个无效链接", file=sys.stderr)
    print(f"解析到 {len(proxies)} 个节点", file=sys.stderr)
    return 0 if proxies else 1


def cmd_normalize_clash(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"用法: {sys.argv[0]} normalize-clash <input-yaml> <output-yaml>", file=sys.stderr)
        return 2
    try:
        raw_proxies = _load_proxies_from_yaml(Path(argv[0]))
    except Exception as exc:
        print(f"错误: YAML 转换失败: {exc}", file=sys.stderr)
        return 1

    normalized: list[dict[str, Any]] = []
    for item in raw_proxies:
        spec = PROTOCOLS.get(_as_str(item.get("type")))
        if spec:
            normalized.append(spec.normalize_proxy(item))

    _write_proxies_yaml(normalized, Path(argv[1]))
    return 0


def cmd_filter_names(argv: list[str]) -> int:
    if len(argv) != 2:
        print(f"用法: {sys.argv[0]} filter-names <proxies-yaml> <info-pattern>", file=sys.stderr)
        return 2
    info_re = re.compile(argv[1]) if argv[1] else None
    for item in _load_proxies_from_yaml(Path(argv[0])):
        name = _as_str(item.get("name"))
        if not name:
            continue
        if info_re and info_re.search(name):
            continue
        if _is_valid_proxy(item) is not None:
            print(name)
    return 0


def cmd_region_nodes(argv: list[str]) -> int:
    if len(argv) != 3:
        print(f"用法: {sys.argv[0]} region-nodes <proxies-yaml> <region-name> <info-pattern>", file=sys.stderr)
        return 2
    region_re = re.compile(argv[1])
    info_re = re.compile(argv[2]) if argv[2] else None
    for item in _load_proxies_from_yaml(Path(argv[0])):
        name = _as_str(item.get("name"))
        if not name or not region_re.search(name):
            continue
        if info_re and info_re.search(name):
            continue
        spec = _is_valid_proxy(item)
        if spec is None:
            continue
        server = _as_str(item.get("server"))
        port = _as_str(item.get("port"))
        uuid = _as_str(item.get("uuid")) or "-"
        password = _as_str(item.get("password")) or "-"
        cipher = _as_str(item.get("cipher")) or "-"
        alter_id = _as_str(_as_int(item.get("alterId"), 0))
        opts_json = json.dumps(spec.build_opts(item), separators=(",", ":"), ensure_ascii=False)
        opts_b64 = base64.b64encode(opts_json.encode("utf-8")).decode("ascii")
        print(f"{name}::::{spec.name}::::{server}::::{port}::::{uuid}::::{password}::::{cipher}::::{alter_id}::::{opts_b64}")
    return 0


def cmd_outbound(argv: list[str]) -> int:
    if argv:
        print(f"用法: {sys.argv[0]} outbound < node.json", file=sys.stderr)
        return 2
    node = json.loads(sys.stdin.read())
    node_type = _as_str(node.get("type"))
    spec = PROTOCOLS.get(node_type)
    if spec is None:
        supported = ", ".join(PROTOCOLS.keys())
        print(f"错误: 不支持的协议 '{node_type}'（支持: {supported}）", file=sys.stderr)
        return 1
    print(json.dumps(spec.build_outbound(node), indent=2, ensure_ascii=False))
    return 0


def cmd_list(_: list[str]) -> int:
    for name in PROTOCOLS:
        print(name)
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(
            f"用法: {sys.argv[0]} <parse-uri|normalize-clash|filter-names|region-nodes|outbound|list> ...",
            file=sys.stderr,
        )
        return 2
    sub = sys.argv[1]
    args = sys.argv[2:]
    commands = {
        "parse-uri": cmd_parse_uri,
        "normalize-clash": cmd_normalize_clash,
        "filter-names": cmd_filter_names,
        "region-nodes": cmd_region_nodes,
        "outbound": cmd_outbound,
        "list": cmd_list,
    }
    handler = commands.get(sub)
    if handler is None:
        print(f"错误: 未知子命令 '{sub}'", file=sys.stderr)
        return 2
    return handler(args)


if __name__ == "__main__":
    raise SystemExit(main())
