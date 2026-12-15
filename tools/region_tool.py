#!/usr/bin/env python3
"""Local region metadata and firewall command helper."""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import re
import shutil
import sys
import unicodedata
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_REGIONS_JSON = ROOT / "data" / "regions.json"
DEFAULT_DATA_DIR = ROOT / "data"
SET_NAME = "po0_region_whitelist"
STAGING_SET_NAME = f"{SET_NAME}_next"
CHAIN_NAME = "PO0_REGION_WHITELIST"


def load_metadata(regions_json: Path) -> dict:
    return json.loads(regions_json.read_text(encoding="utf-8"))


def list_provinces(metadata: dict) -> list[tuple[int, str, str]]:
    return [
        (index, str(province["code"]), str(province["name"]))
        for index, province in enumerate(metadata["provinces"], 1)
    ]


def find_province(metadata: dict, code: str) -> dict:
    for province in metadata["provinces"]:
        if str(province["code"]) == code:
            return province
    raise SystemExit(f"Unknown province code: {code}")


def resolve_province(metadata: dict, selector: str) -> dict:
    selector = selector.strip()
    normalized = normalize_name(selector)
    matches = []
    for index, province in enumerate(metadata["provinces"], 1):
        province_name = str(province["name"])
        if (
            selector == str(index)
            or selector == str(province["code"])
            or selector == province_name
            or normalized == normalize_name(province_name)
        ):
            matches.append(province)
    if len(matches) == 1:
        return matches[0]
    if not matches:
        raise SystemExit(f"未找到省份：{selector}")
    raise SystemExit(f"省份名称不唯一：{selector}")


def resolve_city(metadata: dict, province_selector: str, city_selector: str) -> dict:
    province = resolve_province(metadata, province_selector)
    city_selector = city_selector.strip()
    normalized = normalize_name(city_selector)
    for index, city in enumerate(province.get("cities", []), 1):
        city_name = str(city["name"])
        if (
            city_selector == str(index)
            or city_selector == str(city["code"])
            or city_selector == city_name
            or normalized == normalize_name(city_name)
        ):
            return city
    raise SystemExit(f"在 {province['name']} 中未找到城市：{city_selector}")


def normalize_name(name: str) -> str:
    suffixes = [
        "特别行政区",
        "维吾尔自治区",
        "壮族自治区",
        "回族自治区",
        "自治区",
        "省",
        "市",
        "地区",
        "盟",
    ]
    result = name.strip()
    for suffix in suffixes:
        if result.endswith(suffix):
            result = result[: -len(suffix)]
            break
    return result


def list_cities(metadata: dict, province_code: str) -> list[tuple[int, str, str]]:
    province = find_province(metadata, province_code)
    return [
        (index, str(city["code"]), str(city["name"]))
        for index, city in enumerate(province.get("cities", []), 1)
    ]


def find_region_file(metadata: dict, code: str) -> str:
    for province in metadata["provinces"]:
        if str(province["code"]) == code:
            return str(province["file"])
        for city in province.get("cities", []):
            if str(city["code"]) == code:
                return str(city["file"])
    raise SystemExit(f"Unknown region code: {code}")


def collect_cidrs(metadata: dict, data_dir: Path, codes: list[str]) -> list[str]:
    seen: set[str] = set()
    cidrs: list[str] = []

    for code in codes:
        region_file = data_dir / find_region_file(metadata, code)
        if not region_file.exists():
            raise SystemExit(f"Missing region file: {region_file}")
        for raw_line in region_file.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            ipaddress.ip_network(line, strict=False)
            if line not in seen:
                seen.add(line)
                cidrs.append(line)

    if not cidrs:
        raise SystemExit("Selected regions contain no CIDR ranges")
    return cidrs


def normalize_network(value: str) -> str:
    try:
        network = ipaddress.ip_network(value.strip(), strict=False)
    except ValueError:
        raise SystemExit(f"无效的 IPv4 或 CIDR：{value}") from None
    if network.version != 4:
        raise SystemExit(f"Only IPv4 is supported: {value}")
    return str(network)


def normalize_networks(values: list[str]) -> list[str]:
    return list(dict.fromkeys(normalize_network(value) for value in values))


def render_ipset_restore(
    cidrs: list[str],
    client_ip: str = "",
    allow_ips: list[str] | None = None,
) -> str:
    lines = [
        f"create {SET_NAME} hash:net family inet -exist",
        f"create {STAGING_SET_NAME} hash:net family inet -exist",
        f"flush {STAGING_SET_NAME}",
    ]
    extra = ([client_ip] if client_ip else []) + (allow_ips or [])
    for cidr in dict.fromkeys([*cidrs, *normalize_networks(extra)]):
        lines.append(f"add {STAGING_SET_NAME} {cidr}")
    lines.extend(
        [
            f"swap {STAGING_SET_NAME} {SET_NAME}",
            f"destroy {STAGING_SET_NAME}",
        ]
    )
    return "\n".join(lines)


def forward_rule(mode: str) -> str:
    protocol = {"tcp": "-p tcp ", "all": ""}[mode]
    # A negative match drops only disallowed traffic. Allowed packets still
    # traverse the host's filter/FORWARD (including Docker's own rules).
    return (
        f"{protocol}-m conntrack ! --ctstate ESTABLISHED,RELATED "
        f"-m set ! --match-set {SET_NAME} src -m comment --comment po0-fwd-{mode} -j DROP"
    )


def render_forward_commands(mode: str) -> list[str]:
    commands = []
    if mode != "off":
        rule = forward_rule(mode)
        commands.append(
            f"iptables -t mangle -C FORWARD {rule} 2>/dev/null || "
            f"iptables -t mangle -I FORWARD 1 {rule}"
        )
    for other in ("tcp", "all"):
        if other != mode:
            rule = forward_rule(other)
            commands.append(
                f"while iptables -t mangle -C FORWARD {rule} 2>/dev/null; "
                f"do iptables -t mangle -D FORWARD {rule}; done"
            )
    # Remove the former filter/FORWARD jump, which shared INPUT's ACCEPT rules.
    commands.append(
        f"while iptables -C FORWARD -j {CHAIN_NAME} 2>/dev/null; "
        f"do iptables -D FORWARD -j {CHAIN_NAME}; done"
    )
    return commands


def render_iptables_commands(forward: str) -> list[str]:
    commands = [
        *render_forward_commands(forward),
        f"iptables -N {CHAIN_NAME} 2>/dev/null || true",
        f"iptables -F {CHAIN_NAME}",
        f"iptables -C INPUT -j {CHAIN_NAME} 2>/dev/null || iptables -I INPUT 1 -j {CHAIN_NAME}",
    ]
    commands.extend(
        [
            f"iptables -A {CHAIN_NAME} -i lo -j ACCEPT",
            f"iptables -A {CHAIN_NAME} -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT",
            f"iptables -A {CHAIN_NAME} -m set --match-set {SET_NAME} src -j ACCEPT",
            f"iptables -A {CHAIN_NAME} -j REJECT",
        ]
    )
    return commands


def render_apply_script(
    cidrs: list[str],
    client_ip: str = "",
    forward: str = "tcp",
    allow_ips: list[str] | None = None,
) -> str:
    lines = ["ipset restore <<'__PO0_IPSET__'"]
    lines.extend(render_ipset_restore(cidrs, client_ip, allow_ips).splitlines())
    lines.extend(["__PO0_IPSET__", *render_iptables_commands(forward)])
    return "\n".join(lines)


def render_clear_commands() -> list[str]:
    commands = [
        *render_forward_commands("off"),
        f"while iptables -C INPUT -j {CHAIN_NAME} 2>/dev/null; "
        f"do iptables -D INPUT -j {CHAIN_NAME}; done",
    ]
    commands.extend(
        [
            f"iptables -F {CHAIN_NAME} 2>/dev/null || true",
            f"iptables -X {CHAIN_NAME} 2>/dev/null || true",
            f"ipset destroy {SET_NAME} 2>/dev/null || true",
            f"ipset destroy {STAGING_SET_NAME} 2>/dev/null || true",
        ]
    )
    return commands


def print_rows(rows: list[tuple[int, str, str]]) -> None:
    for index, code, name in rows:
        print(f"{index}\t{code}\t{name}")


def show_grid(rows: list[tuple[int, str, str]]) -> None:
    def width(text: str) -> int:
        return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)

    color = sys.stdout.isatty() and os.getenv("TERM", "dumb") != "dumb" and not os.getenv("NO_COLOR")
    accent, reset = ("\033[1;36m", "\033[0m") if color else ("", "")
    cell = max(width(name) for _, _, name in rows) + 7
    columns = max(1, min(4, (shutil.get_terminal_size().columns - 2) // cell))
    for start in range(0, len(rows), columns):
        cells = [
            f"{accent}{index:>2}.{reset} {name}" + " " * (cell - 4 - width(name))
            for index, _, name in rows[start : start + columns]
        ]
        print("  " + "".join(cells).rstrip())


def show_provinces(metadata: dict) -> None:
    print("  可选省份：")
    show_grid(list_provinces(metadata))


def show_cities(metadata: dict, province_selector: str) -> None:
    province = resolve_province(metadata, province_selector)
    print(f"  {province['name']} 可选城市：")
    cities = list_cities(metadata, str(province["code"]))
    whole = "全市" if str(province["name"]).endswith("市") else "全省"
    show_grid([(0, str(province["code"]), whole), *cities])


def resolve_selection(metadata: dict, text: str, province: str | None) -> None:
    """Emit complete, de-duplicated selections only after every token resolves."""
    tokens = re.findall(r"[^\s,，、]+", text)
    if not tokens:
        raise SystemExit("请输入编号或地区名称。")
    if province is None:
        regions = [resolve_province(metadata, token) for token in tokens]
    elif len(tokens) == 1 and tokens[0] in {"0", "全省", "全市"}:
        regions = [find_province(metadata, province)]
    else:
        regions = [resolve_city(metadata, province, token) for token in tokens]
    for code, region in {r["code"]: r for r in regions}.items():
        print(f"{code}\t{region['name']}\t{len(region.get('cities', []))}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--regions-json", type=Path, default=DEFAULT_REGIONS_JSON)
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR)
    subparsers = parser.add_subparsers(dest="command", required=True)

    subparsers.add_parser("list-provinces")
    subparsers.add_parser("show-provinces")

    cities = subparsers.add_parser("list-cities")
    cities.add_argument("province_code")

    show_cities_parser = subparsers.add_parser("show-cities")
    show_cities_parser.add_argument("province_selector")

    resolve_province_parser = subparsers.add_parser("resolve-province")
    resolve_province_parser.add_argument("selector")

    resolve_city_parser = subparsers.add_parser("resolve-city")
    resolve_city_parser.add_argument("province_selector")
    resolve_city_parser.add_argument("city_selector")

    selection = subparsers.add_parser("resolve-selection")
    selection.add_argument("--province")
    selection.add_argument("text")

    cidrs = subparsers.add_parser("collect-cidrs")
    cidrs.add_argument("codes", nargs="+")

    ipset_restore = subparsers.add_parser("render-ipset-restore")
    ipset_restore.add_argument("--client-ip", default="")
    ipset_restore.add_argument("--allow-ip", action="append", default=[])
    ipset_restore.add_argument("codes", nargs="+")

    iptables_commands = subparsers.add_parser("render-iptables")
    render_apply = subparsers.add_parser("render-apply")
    for target in (iptables_commands, render_apply):
        options = target.add_mutually_exclusive_group()
        options.add_argument("--include-forward", "--with-forward", dest="forward", action="store_const", const="all")
        options.add_argument("--no-forward", dest="forward", action="store_const", const="off")
        options.add_argument("--tcp-forward", dest="forward", action="store_const", const="tcp")
        target.set_defaults(forward="tcp")
    render_apply.add_argument("--client-ip", default="")
    render_apply.add_argument("--allow-ip", action="append", default=[])
    render_apply.add_argument("codes", nargs="+")

    subparsers.add_parser("render-clear")

    normalize_network_parser = subparsers.add_parser("normalize-network")
    normalize_network_parser.add_argument("value")
    return parser


def main() -> int:
    args = build_parser().parse_args()
    metadata = load_metadata(args.regions_json)

    if args.command == "list-provinces":
        print_rows(list_provinces(metadata))
    elif args.command == "show-provinces":
        show_provinces(metadata)
    elif args.command == "list-cities":
        print_rows(list_cities(metadata, args.province_code))
    elif args.command == "show-cities":
        show_cities(metadata, args.province_selector)
    elif args.command == "resolve-province":
        print(resolve_province(metadata, args.selector)["code"])
    elif args.command == "resolve-city":
        print(resolve_city(metadata, args.province_selector, args.city_selector)["code"])
    elif args.command == "resolve-selection":
        resolve_selection(metadata, args.text, args.province)
    elif args.command == "collect-cidrs":
        print("\n".join(collect_cidrs(metadata, args.data_dir, args.codes)))
    elif args.command == "render-ipset-restore":
        cidrs = collect_cidrs(metadata, args.data_dir, args.codes)
        print(render_ipset_restore(cidrs, args.client_ip, args.allow_ip))
    elif args.command == "render-iptables":
        print("\n".join(render_iptables_commands(args.forward)))
    elif args.command == "render-apply":
        cidrs = collect_cidrs(metadata, args.data_dir, args.codes)
        print(
            render_apply_script(
                cidrs,
                args.client_ip,
                args.forward,
                args.allow_ip,
            )
        )
    elif args.command == "render-clear":
        print("\n".join(render_clear_commands()))
    elif args.command == "normalize-network":
        print(normalize_network(args.value))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
