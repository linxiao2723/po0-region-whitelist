"""Exercise the interactive flows without changing the host firewall."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASH = shutil.which("bash")


@unittest.skipUnless(BASH, "requires Bash")
class TerminalTests(unittest.TestCase):
    def run_script(self, *args, answers="", **env):
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run(
                [BASH, *args],
                cwd=ROOT,
                input=answers.encode(),
                capture_output=True,
                timeout=20,
                env={
                    **os.environ,
                    "REGIONS_JSON": "tests/fixtures/regions.json",
                    "DATA_DIR": "tests/fixtures",
                    "PO0_STATE_DIR": tmp,
                    "PO0_DEST": tmp,
                    "NO_COLOR": "1",
                    "SSH_CONNECTION": "",
                    "PO0_INCLUDE_FORWARD": "tcp",
                    "PO0_PERSIST": "1",
                    **env,
                },
            )
            self.assertEqual(list(Path(tmp).iterdir()), [])
            return result.returncode, result.stdout.decode(), result.stderr.decode()

    def test_menu_recovers_from_bad_selections_and_summarizes_without_dumping_rules(self):
        rc, out, ui = self.run_script(
            "quick_start.sh", "menu", "--with-forward",
            answers="p\n1\n未知\n1\nb\n测试，2、1\n3\n甲,2,乙\nbad\n203.0.113.9/24\n\n0\n",
        )
        self.assertEqual(rc, 0, ui)
        self.assertEqual(out, "")
        self.assertNotIn("\033", ui)
        self.assertIn("未找到省份", ui)
        self.assertIn("未找到城市", ui)
        self.assertNotIn("Traceback", ui)
        summary = ui.split("3/3")[-1]
        self.assertEqual(summary.count("测试省 / 乙市"), 1)
        for item in ("测试省 / 甲市", "直辖市（全市）", "203.0.113.0/24", "入站 + 转发", "开机恢复  关"):
            self.assertIn(item, summary)

    def test_dry_run_is_redirectable_and_deduplicates_ssh_ip(self):
        rc, out, ui = self.run_script(
            "install.sh", "dry-run", "--allow-ip", "198.51.100.8",
            answers="1\n0\n\n\n",
            SSH_CONNECTION="198.51.100.8 5678 192.0.2.1 22",
        )
        self.assertEqual(rc, 0, ui)
        self.assertTrue(out.startswith("ipset restore <<"), out)
        self.assertIn("测试省（全省）", ui)
        self.assertEqual(out.count("198.51.100.8/32"), 1)

    def test_cancel_before_apply_needs_no_root_or_firewall(self):
        rc, out, ui = self.run_script("install.sh", "apply", answers="1\nq\n")
        self.assertEqual(rc, 0, ui)
        self.assertIn("已取消", ui)
        self.assertEqual(out, "")

    def test_forward_selection_reaches_preview_and_commands(self):
        rc, out, ui = self.run_script("quick_start.sh", answers="f\n1\n1\n2\n\nd\n0\n",
                                      PO0_INCLUDE_FORWARD="0")
        self.assertEqual(rc, 0, ui)
        self.assertIn("入站 + TCP 转发", ui.split("3/3")[-1])
        self.assertIn("-t mangle -I FORWARD 1 -p tcp", out)
        self.assertNotIn("-I FORWARD 1 -m conntrack", out)

    def test_clear_requires_confirmation_in_menu(self):
        rc, out, ui = self.run_script("quick_start.sh", answers="c\n\n0\n")
        self.assertEqual(rc, 0, ui)
        self.assertIn("CLEAR", ui)
        self.assertEqual(out, "")

    def test_custom_mirror_must_use_https(self):
        rc, _, err = self.run_script("bootstrap.sh", PO0_ARCHIVE_URL="http://example.invalid:9080/po0.tar.gz")
        self.assertNotEqual(rc, 0)
        self.assertIn("HTTPS", err)
