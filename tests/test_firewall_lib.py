import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "fixtures"
TOOL = ROOT / "tools" / "region_tool.py"
INSTALL_SH = ROOT / "install.sh"
BOOTSTRAP_SH = ROOT / "bootstrap.sh"
FIREWALL_LIB = ROOT / "tools" / "firewall_lib.sh"


def run_tool(*args: str) -> subprocess.CompletedProcess[str]:
    command = [
        sys.executable,
        str(TOOL),
        "--regions-json",
        str(FIXTURES / "regions.json"),
        "--data-dir",
        str(FIXTURES),
        *args,
    ]
    return subprocess.run(command, text=True, capture_output=True, check=False)


class FirewallLibTests(unittest.TestCase):
    def test_lists_provinces_with_indices(self):
        result = run_tool("list-provinces")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1\t990000\t测试省", result.stdout)
        self.assertIn("2\t980000\t直辖市", result.stdout)

    def test_lists_cities_for_province(self):
        result = run_tool("list-cities", "990000")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1\t990100\t甲市", result.stdout)
        self.assertIn("2\t990200\t乙市", result.stdout)

    def test_collects_unique_cidrs_for_multiple_region_codes(self):
        result = run_tool("collect-cidrs", "990100", "990200")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            ["10.0.0.0/8", "198.51.100.0/24", "203.0.113.0/24"],
        )

    def test_renders_atomic_ipset_restore_with_client_ip(self):
        result = run_tool("render-ipset-restore", "--client-ip", "198.51.100.88", "990100")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("create po0_region_whitelist hash:net family inet -exist", result.stdout)
        self.assertIn("create po0_region_whitelist_next hash:net family inet -exist", result.stdout)
        self.assertIn("add po0_region_whitelist_next 10.0.0.0/8", result.stdout)
        self.assertIn("add po0_region_whitelist_next 198.51.100.88/32", result.stdout)
        self.assertIn("swap po0_region_whitelist_next po0_region_whitelist", result.stdout)
        self.assertIn("destroy po0_region_whitelist_next", result.stdout)

    def test_normalizes_custom_ipv4_and_cidr_entries(self):
        address = run_tool("normalize-network", "198.51.100.88")
        network = run_tool("normalize-network", "203.0.113.9/24")

        self.assertEqual(address.returncode, 0, address.stderr)
        self.assertEqual(network.returncode, 0, network.stderr)
        self.assertEqual(address.stdout.strip(), "198.51.100.88/32")
        self.assertEqual(network.stdout.strip(), "203.0.113.0/24")

    def test_rejects_ipv6_custom_allow_entries(self):
        result = run_tool("normalize-network", "2001:db8::1")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Only IPv4 is supported", result.stderr)

    def test_renders_custom_allow_entries_in_ipset_restore(self):
        result = run_tool(
            "render-ipset-restore",
            "--allow-ip",
            "198.51.100.88",
            "--allow-ip",
            "203.0.113.9/24",
            "990100",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("add po0_region_whitelist_next 198.51.100.88/32", result.stdout)
        self.assertIn("add po0_region_whitelist_next 203.0.113.0/24", result.stdout)

    def test_default_filters_tcp_forward_without_bypassing_other_rules(self):
        result = run_tool("render-iptables")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "iptables -C INPUT -j PO0_REGION_WHITELIST 2>/dev/null || "
            "iptables -I INPUT 1 -j PO0_REGION_WHITELIST",
            result.stdout,
        )
        self.assertIn(
            "while iptables -C FORWARD -j PO0_REGION_WHITELIST 2>/dev/null; "
            "do iptables -D FORWARD -j PO0_REGION_WHITELIST; done",
            result.stdout,
        )
        self.assertNotIn("iptables -I FORWARD 1 -j PO0_REGION_WHITELIST", result.stdout)
        inserted = [line for line in result.stdout.splitlines() if "-I FORWARD " in line]
        self.assertEqual(len(inserted), 1)
        self.assertIn("-t mangle -I FORWARD 1 -p tcp", inserted[0])
        self.assertIn("! --ctstate ESTABLISHED,RELATED", inserted[0])
        self.assertIn("! --match-set po0_region_whitelist src", inserted[0])
        self.assertIn("-j DROP", inserted[0])
        self.assertNotIn("ACCEPT", inserted[0])

    def test_all_forward_includes_udp_and_removes_tcp_only_rule(self):
        result = run_tool("render-iptables", "--include-forward")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("-I FORWARD 1 -m conntrack", result.stdout)
        self.assertIn("po0-fwd-all -j DROP", result.stdout)
        self.assertIn("-D FORWARD -p tcp", result.stdout)

    def test_input_only_removes_both_forward_modes(self):
        result = run_tool("render-apply", "--no-forward", "990100")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("-I FORWARD", result.stdout)
        self.assertIn("-I INPUT", result.stdout)
        self.assertIn("-t mangle -D FORWARD -p tcp", result.stdout)
        self.assertIn("-t mangle -D FORWARD -m conntrack", result.stdout)

    def test_render_apply_outputs_shell_script_for_dry_run(self):
        result = run_tool("render-apply", "990100")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ipset restore <<'__PO0_IPSET__'", result.stdout)
        self.assertIn("__PO0_IPSET__", result.stdout)
        self.assertIn("iptables -A PO0_REGION_WHITELIST -j REJECT", result.stdout)

    def test_clear_removes_input_forward_and_staging_set(self):
        result = run_tool("render-clear")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "while iptables -C INPUT -j PO0_REGION_WHITELIST 2>/dev/null; "
            "do iptables -D INPUT -j PO0_REGION_WHITELIST; done",
            result.stdout,
        )
        self.assertIn(
            "while iptables -C FORWARD -j PO0_REGION_WHITELIST 2>/dev/null; "
            "do iptables -D FORWARD -j PO0_REGION_WHITELIST; done",
            result.stdout,
        )
        self.assertIn("ipset destroy po0_region_whitelist_next 2>/dev/null || true", result.stdout)

    def test_show_provinces_renders_cli_table(self):
        result = run_tool("show-provinces")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("可选省份", result.stdout)
        self.assertIn("测试省", result.stdout)
        self.assertIn("直辖市", result.stdout)
        self.assertNotIn("990000", result.stdout)

    def test_show_cities_accepts_province_name(self):
        result = run_tool("show-cities", "测试省")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("测试省", result.stdout)
        self.assertIn("全省", result.stdout)
        self.assertIn("甲市", result.stdout)
        self.assertIn("乙市", result.stdout)
        self.assertNotIn("990100", result.stdout)

    def test_resolves_province_and_city_names_to_codes(self):
        province = run_tool("resolve-province", "测试省")
        city = run_tool("resolve-city", "测试省", "甲市")

        self.assertEqual(province.returncode, 0, province.stderr)
        self.assertEqual(city.returncode, 0, city.stderr)
        self.assertEqual(province.stdout.strip(), "990000")
        self.assertEqual(city.stdout.strip(), "990100")

    def test_install_script_exposes_management_commands_and_flags(self):
        script = INSTALL_SH.read_text(encoding="utf-8")

        self.assertIn("--with-forward", script)
        self.assertIn("--no-persist", script)
        self.assertIn("--allow-ip", script)
        self.assertIn("allow-ip)", script)
        self.assertIn("remove-ip)", script)
        self.assertIn("list-ip)", script)
        self.assertIn("print_modes", script)

    def test_firewall_lib_uses_ipset_restore_and_systemd_persistence(self):
        script = FIREWALL_LIB.read_text(encoding="utf-8")

        self.assertIn("PO0_SERVICE_NAME=\"po0-region-whitelist.service\"", script)
        self.assertIn("PO0_CUSTOM_ALLOW_FILE=", script)
        self.assertIn("ipset restore <<'__PO0_IPSET__'", script)
        self.assertIn("po0_add_custom_allow()", script)
        self.assertIn("po0_remove_custom_allow()", script)
        self.assertIn("done < \"${PO0_CUSTOM_ALLOW_FILE}\"", script)
        self.assertIn("systemctl enable", script)
        self.assertNotIn("eval ", script)

    def test_bootstrap_propagates_http_proxy_through_sudo(self):
        script = BOOTSTRAP_SH.read_text(encoding="utf-8")

        self.assertIn("PO0_HTTP_PROXY", script)
        self.assertIn("export HTTPS_PROXY=", script)
        self.assertIn("sudo env", script)
        self.assertIn("HTTPS_PROXY=\"${PROXY_URL}\"", script)


if __name__ == "__main__":
    unittest.main()
