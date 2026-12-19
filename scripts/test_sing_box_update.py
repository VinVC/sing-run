#!/usr/bin/env python3
"""Unit tests for sing_box_update.py throttling, semver comparison, and offline status."""

import json
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import sing_box_update  # noqa: E402


class SingBoxUpdateTests(unittest.TestCase):
    def test_is_newer(self):
        self.assertTrue(sing_box_update.is_newer("1.14.10", "1.14.1"))
        self.assertTrue(sing_box_update.is_newer("2.0.0", "1.99.99"))
        self.assertFalse(sing_box_update.is_newer("1.14.1", "1.14.1"))
        self.assertFalse(sing_box_update.is_newer("1.13.9", "1.14.1"))
        self.assertFalse(sing_box_update.is_newer("1.15.0-beta.1", "1.14.1"))

    def test_check_throttles_and_status_respects_live_version(self):
        with tempfile.TemporaryDirectory() as td:
            cache = Path(td) / "sing-box-update.json"
            ns = mock.Mock(cache=str(cache), interval_hours=24.0, timeout=1.0, force=False, notify=False)
            with mock.patch.object(sing_box_update, "get_installed_version", return_value="1.14.1"), \
                 mock.patch.object(sing_box_update, "fetch_latest_version", return_value=("1.14.10", "homebrew", "brew upgrade sing-box && sing-run restart")) as fetch:
                sing_box_update.cmd_check(ns)
                self.assertEqual(fetch.call_count, 1)
                # Second call inside interval must not hit the network.
                sing_box_update.cmd_check(ns)
                self.assertEqual(fetch.call_count, 1)

            # Force bypasses throttle.
            ns_force = mock.Mock(cache=str(cache), interval_hours=24.0, timeout=1.0, force=True, notify=False)
            with mock.patch.object(sing_box_update, "get_installed_version", return_value="1.14.1"), \
                 mock.patch.object(sing_box_update, "fetch_latest_version", return_value=("1.14.10", "homebrew", "brew upgrade sing-box && sing-run restart")) as fetch:
                sing_box_update.cmd_check(ns_force)
                self.assertEqual(fetch.call_count, 1)

            # Status prints reminder when live version is still old.
            from io import StringIO
            buf = StringIO()
            with mock.patch.object(sing_box_update, "get_installed_version", return_value="1.14.1"), \
                 mock.patch("sys.stdout", buf):
                sing_box_update.cmd_status(mock.Mock(cache=str(cache)))
            self.assertIn("1.14.1 → 1.14.10", buf.getvalue())

            # Status goes quiet immediately after user upgrades.
            buf2 = StringIO()
            with mock.patch.object(sing_box_update, "get_installed_version", return_value="1.14.10"), \
                 mock.patch("sys.stdout", buf2):
                sing_box_update.cmd_status(mock.Mock(cache=str(cache)))
            self.assertEqual(buf2.getvalue(), "")

    def test_network_failure_does_not_fail_or_corrupt(self):
        with tempfile.TemporaryDirectory() as td:
            cache = Path(td) / "sing-box-update.json"
            ns = mock.Mock(cache=str(cache), interval_hours=24.0, timeout=1.0, force=False, notify=False)
            with mock.patch.object(sing_box_update, "get_installed_version", return_value="1.14.1"), \
                 mock.patch.object(sing_box_update, "fetch_latest_version", return_value=(None, "homebrew", "cmd")):
                rc = sing_box_update.cmd_check(ns)
            self.assertEqual(rc, 0)
            self.assertFalse(cache.exists())


if __name__ == "__main__":
    unittest.main()
