"""Offline ruleset regression tests. Only synthetic SRS files and temporary data."""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import ruleset
import ruleset_schedule as schedule


class Rulesets(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.cache = self.root / "cache"
        self.sources = {}
        src = self.root / "src.json"
        for filename, (kind, name, source, _) in ruleset.LIBRARIES.items():
            rule = {"domain": ["other.test"]}
            if filename == "geosite-cn.srs":
                rule = {"domain_suffix": ["primary.test", "shared.test"]}
            elif filename == "geosite-cn-supplement.srs":
                rule = {"domain_suffix": ["supplement.test", "shared.test"]}
            elif kind == "geoip":
                rule = {"ip_cidr": ["192.0.2.0/31", "2001:db8::/127"]}
            src.write_text(json.dumps({"version": 1, "rules": [rule]}))
            path = self.root / filename
            subprocess.run(["sing-box", "rule-set", "compile", "-o", path, src], check=True)
            self.sources[filename] = kind, name, source, path.as_uri()
        self.registry = patch.dict(ruleset.LIBRARIES, self.sources)
        self.registry.start()
        self.addCleanup(self.registry.stop)
        self.output = io.StringIO()
        stream = contextlib.redirect_stdout(self.output)
        stream.__enter__()
        self.addCleanup(stream.__exit__, None, None, None)

    def update(self):
        return ruleset.update(self.cache, list(self.sources))

    def match(self, target, code, expected):
        self.output.seek(0)
        self.output.truncate()
        self.assertEqual(ruleset.match(self.cache, target), code)
        self.assertIn(expected, self.output.getvalue())

    def test_match(self):
        self.assertEqual(self.update(), 0)
        for target, code, text in [
            ("A.Primary.Test.", 0, "SagerNet · 大陆域名"),
            ("supplement.test", 0, "MetaCubeX"),
            ("shared.test", 0, "命中 2 个"),
            ("unlisted.test", 1, "全部未命中"),
            ("192.0.2.1", 0, "1/1"),
            ("192.0.2.2", 1, "全部未命中"),
            ("2001:db8::1", 0, "1/1"),
            ("2001:db8::2", 1, "全部未命中"),
        ]:
            self.match(target, code, text)
        (self.cache / "geosite-cn.srs").unlink()
        (self.cache / "geosite-google.srs").write_bytes(b"broken")
        self.match("shared.test", 2, "已检查 4/6 个库，命中 1 个")
        for value in ("http://example.test", "192.0.2.300", "2001::db8::1", "192.0.2.0/24", "bad name", "-"):
            with self.assertRaises(ValueError, msg=value):
                ruleset.normalize(value)

    def test_status_for_existing_cache(self):
        name = "geosite-cn.srs"
        self.cache.mkdir()
        (self.cache / name).write_bytes((self.root / name).read_bytes())

        def status_text():
            with io.StringIO() as output, contextlib.redirect_stdout(output), \
                    patch.object(schedule, "status", return_value="关闭"):
                ruleset.status(self.cache)
                return output.getvalue()

        self.assertIn(f"{name}  已缓存\n  暂无检查记录", status_text())
        self.assertEqual(ruleset.update(self.cache, [name]), 0)
        checked = ruleset.read_state(self.cache)["files"][name]["checked"]
        self.assertIn(f"最近检查 {checked} · 内容未变\n", status_text())
        (self.root / name).write_bytes((self.root / "geosite-google.srs").read_bytes())
        self.assertEqual(ruleset.update(self.cache, [name]), 0)
        changed = ruleset.read_state(self.cache)["files"][name]["changed"]
        self.assertEqual(ruleset.update(self.cache, [name]), 0)
        self.assertIn(f"内容未变 · 上次内容变更 {changed}", status_text())

    def test_partial_update_and_lock_recovery(self):
        self.assertEqual(self.update(), 0)
        file = self.cache / "geosite-cn.srs"
        mtime = file.stat().st_mtime_ns
        self.assertEqual(self.update(), 0)
        self.assertEqual(file.stat().st_mtime_ns, mtime)
        (self.root / file.name).write_bytes(b"broken")
        (self.cache / "geosite-google.srs").unlink()
        (self.root / "geosite-google.srs").unlink()
        self.assertEqual(self.update(), 1)
        self.assertEqual(file.stat().st_mtime_ns, mtime)
        state = ruleset.read_state(self.cache)
        self.assertIn("沿用旧库", state["files"][file.name]["result"])
        self.assertIn("本地无库", state["files"]["geosite-google.srs"]["result"])
        self.assertIn("失败 2", state["batch"])
        # Kill a real lock owner between staging and publication.
        child = subprocess.Popen(
            [os.sys.executable, "-c", "import fcntl,sys,time; "
             "f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_EX); "
             "print('locked',flush=True); time.sleep(30)", str(self.cache / ".update.lock")],
            stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(child.stdout.readline().strip(), "locked")
            self.assertEqual(self.update(), 1)
            (self.cache / ".download-interrupted").write_bytes(b"incomplete")
        finally:
            child.kill()
            child.wait(timeout=5)
            child.stdout.close()
        self.assertEqual(ruleset.update(self.cache, [file.name], missing_only=True), 0)
        self.assertFalse((self.cache / ".download-interrupted").exists())
        self.assertEqual(file.stat().st_mtime_ns, mtime)


class ScheduleTests(unittest.TestCase):
    def test_platform_jobs_and_reconfiguration(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(Path, "home", return_value=Path(tmp)):
            env = patch.dict(os.environ, {"XDG_CONFIG_HOME": str(Path(tmp) / ".config")})
            env.start()
            self.addCleanup(env.stop)
            for job in (schedule.LaunchAgent(), schedule.UserTimer()):
                active = False

                def start():
                    nonlocal active
                    active = True

                def stop():
                    nonlocal active
                    active = False

                with patch.object(schedule, "backend", return_value=job), \
                        patch.object(job, "active", side_effect=lambda: active), \
                        patch.object(job, "start", side_effect=start) as starts, \
                        patch.object(job, "stop", side_effect=stop), patch.object(schedule, "run"):
                    cache = Path(tmp) / "cache"
                    self.assertEqual(schedule.status(), "关闭")
                    schedule.configure("on", "10:00", cache)
                    schedule.configure("on", "10:00", cache)
                    self.assertEqual(starts.call_count, 1)
                    self.assertIn("10:00", schedule.status())
                    with self.assertRaises(ValueError):
                        schedule.configure("on", "24:77", cache)
                    self.assertEqual(job.configured_time(), "10:00")
                    schedule.configure("on", "03:30", cache)
                    self.assertIn("03:30", schedule.status())
                    def fail_once():
                        if job.configured_time() == "04:30":
                            raise RuntimeError("registration failed")
                        start()
                    starts.side_effect = fail_once
                    with self.assertRaises(RuntimeError):
                        schedule.configure("on", "04:30", cache)
                    self.assertIn("开启，每日 03:30", schedule.status())
                    with patch.object(job, "worker_exists", return_value=False):
                        self.assertIn("路径已失效", schedule.status())
                    active = False
                    self.assertIn("未启用", schedule.status())
                    schedule.configure("off", None, cache)
                    schedule.configure("off", None, cache)
                    self.assertEqual(schedule.status(), "关闭")


if __name__ == "__main__":
    unittest.main()
