#!/usr/bin/env python3
"""Run subscription updates and Docker command routing with synthetic sources."""

import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parent.parent
URI = "vmess://" + base64.b64encode(json.dumps({
    "v": "2", "ps": "日本 Fixture", "add": "node.example.test", "port": "443",
    "id": "11111111-1111-1111-1111-111111111111", "aid": "0", "net": "tcp",
}).encode()).decode()
SUBSCRIPTION = base64.b64encode((URI + "\n").encode()).decode()


class SourceUpdateTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / "app"
        self.app.mkdir()
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                        TMPDIR=str(self.root), TEST_ROOT=str(self.root),
                        TEST_SUBSCRIPTION=SUBSCRIPTION)
        self.env.pop("SING_RUN_PROXIES_DIR", None)
        for module in REPO.glob("sing-run-*.sh"):
            (self.app / module.name).symlink_to(module)
        shutil.copyfile(REPO / "sing-run.sh", self.app / "sing-run.sh")
        (self.app / "scripts").symlink_to(REPO / "scripts", target_is_directory=True)
        (self.app / "sources.sh").write_text('''
SING_RUN_PROXIES_DIR="$TEST_ROOT"
SING_RUN_SOURCE_DEFS=(
    "Plugin fixture | demo | $TEST_SUBSCRIPTION"
    "URL fixture | remote | https://example.test/sub"
    "Local fixture | local |"
)
''')
        plugin = self.app / "plugins" / "fixture"
        plugin.mkdir(parents=True)
        (plugin / "init.zsh").write_text('''
_fixture_fetch() {
    print -r -- plugin >> "$TEST_ROOT/requests"
    if [[ -n "${TEST_PLUGIN_FAIL:-}" ]]; then
        print -u2 -- "fixture download failed"
        return 1
    fi
    print -r -- "$TEST_SUBSCRIPTION" > "$1"
}
sing_plugin "fixture" "Synthetic subscription source"
sing_source_fetcher demo _fixture_fetch
''')
        self.input = self.root / "input.txt"
        self.input.write_text(SUBSCRIPTION)
        (self.app / "data").mkdir()
        (self.app / "data/local").write_text(SUBSCRIPTION)
        curl = self.bin / "curl"
        curl.write_text('''#!/usr/bin/env python3
import os, pathlib, sys
args = sys.argv[1:]
with open(pathlib.Path(os.environ["TEST_ROOT"]) / "requests", "a") as out:
    print(args[args.index("-L") + 1], file=out)
pathlib.Path(args[args.index("-o") + 1]).write_text(os.environ["TEST_SUBSCRIPTION"])
''')
        curl.chmod(0o755)

    def invoke(self, *args, **env):
        return subprocess.run(
            ["zsh", "-f", "-e", "-c", 'SING_PLUGIN_PATH=("$1"); source "$2"; shift 2; '
             'SING_RUN_DIR="$TEST_ROOT"; _sing_instance_is_running() { return 1; }; sing-run "$@"',
             "test", str(self.app / "plugins"), str(self.app / "sing-run.sh"), *args],
            env=dict(self.env, **env), capture_output=True, text=True, timeout=20,
        )

    def update(self, *args, **env):
        return self.invoke("update-nodes", *args, **env)

    def test_manual_expiry_update(self):
        nodes = self.root / "proxies-demo.yaml"
        nodes.write_text("proxies: []\n")
        cache = self.root / "subscription-expiry/demo.date"
        for args in ((), ("demo",), ("unknown", "2099-12-20")):
            result = self.invoke("update-date", *args)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertFalse(cache.exists())

        result = self.invoke("update-date", "demo", "2099-12-20")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(cache.read_text(), "2099-12-20\n")
        for invalid in ("2099-02-29", "20991220", "--help"):
            result = self.invoke("update-date", "demo", invalid)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertEqual(cache.read_text(), "2099-12-20\n")

        result = self.invoke("sources")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("0 个节点 · 到期 2099-12-20 · 剩余 ", result.stdout)
        result = self.invoke("update-date", "demo", "2000-01-01")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("到期 2000-01-01", self.invoke("sources").stdout)
        self.assertFalse((self.root / "requests").exists())

    def test_plugin_default_and_manual_overrides(self):
        requests = self.root / "requests"
        for args, expected in (
            (("demo",), ["plugin"]),
            (("demo", "--string", SUBSCRIPTION), []),
            (("demo", "--file", str(self.input)), []),
            (("demo", "--url", "https://example.test/manual"), ["https://example.test/manual"]),
            (("remote",), ["https://example.test/sub"]),
            (("local",), []),
        ):
            with self.subTest(source=args[0], method=args[1:2]):
                requests.unlink(missing_ok=True)
                target = self.root / f"proxies-{args[0]}.yaml"
                target.unlink(missing_ok=True)
                result = self.update(*args)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("node.example.test", target.read_text())
                self.assertEqual(requests.read_text().splitlines() if requests.exists() else [], expected)

    def test_batch_reports_failure_and_updates_remaining_sources(self):
        for args in ((), ("all",)):
            with self.subTest(args=args):
                for target in self.root.glob("proxies-*.yaml"):
                    target.unlink()
                result = self.update(*args, TEST_PLUGIN_FAIL="1")
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("fixture download failed", result.stderr)
                self.assertFalse((self.root / "proxies-demo.yaml").exists())
                self.assertTrue((self.root / "proxies-remote.yaml").is_file())
                self.assertTrue((self.root / "proxies-local.yaml").is_file())

    def test_save_failure_retains_existing_nodes(self):
        target = self.root / "proxies-demo.yaml"
        target.write_text("previous nodes\n")
        mv = self.bin / "mv"
        mv.write_text("#!/bin/sh\nexit 1\n")
        mv.chmod(0o755)
        result = self.update("demo")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("无法保存节点文件", result.stderr)
        self.assertNotIn("更新完成", result.stdout)
        self.assertEqual(target.read_text(), "previous nodes\n")
        self.assertFalse(list(self.root.glob(".sing-run-proxies.*")))
        self.assertFalse(list(self.root.glob("sing-run-plugin-*")))

    def test_docker_entrypoint_forwards_management_arguments(self):
        (self.app / "sing-run.sh").write_text('''
typeset -A SING_RUN_REGIONS=(jp 日本 tw 台湾)
sing-run() {
    printf '<%s>\\n' "$@"
    return 7
}
_sing_source_set_instance() {
    printf '<%s>\\n' "$@"
    return 8
}
''')
        script = self.app / "docker-entrypoint.sh"
        script.write_text((REPO / "docker-entrypoint.sh").read_text().replace("/app/", f"{self.app}/"))
        env = dict(self.env, SING_RUN_REGION="tw", SING_RUN_SOURCE="", SING_RUN_NODE="")
        result = subprocess.run(
            ["zsh", "-f", str(script), "update-nodes", "jp", "--string", "synthetic subscription"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 7, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["<update-nodes>", "<jp>", "<--string>", "<synthetic subscription>"])
        result = subprocess.run(
            ["zsh", "-f", str(script), "jp", "--source", "example"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["<tw>", "<example>"])


if __name__ == "__main__":
    unittest.main()
