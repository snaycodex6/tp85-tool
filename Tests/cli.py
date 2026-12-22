"""Contrôles du client Python sans accès matériel."""
from contextlib import ExitStack, redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import tp85tool as cli


def success(**data):
    return {"ok": True, "data": data}


class Commands(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        enter = stack.enter_context
        self.run_action = enter(patch.object(cli, "run_action"))
        self.clock = enter(patch.object(cli, "time"))
        self.clock.monotonic.side_effect = range(0, 90, 3)
        self.out = enter(redirect_stdout(StringIO()))
        self.err = enter(redirect_stderr(StringIO()))

    def switch(self, target, pending, *reads):
        self.run_action.side_effect = [
            success(devices=[{"id": "usb", "session": "1"}]),
            success(pending=pending, interface=target), *reads
        ]
        with patch.object(sys, "argv", ["tp85tool", "--usb", "switch", target]):
            cli.main()

    def test_empty_usb_id(self):
        self.run_action.return_value = success(devices=[{"id": "usb", "session": "1"}])
        with patch.object(sys, "argv", ["tp85tool", "--usb", "--usb-id", "", "test"]):
            with self.assertRaises(SystemExit):
                cli.main()
        self.run_action.assert_not_called()

    def test_select_usb_id(self):
        devices = [{"id": name, "session": name} for name in ("a", "b")]
        self.run_action.side_effect = [success(devices=devices), success(), success(devices=devices)]
        with patch.object(sys, "argv", ["tp85tool", "--usb", "--usb-id", "b", "status"]):
            cli.main()
        self.assertEqual(self.run_action.call_args.args[0]["usb_id"], "b")
        with patch.object(sys, "argv", ["tp85tool", "--usb", "--usb-id", "c", "status"]):
            with self.assertRaises(SystemExit):
                cli.main()
        self.assertEqual(self.run_action.call_count, 3)

    def test_already_active(self):
        with patch.object(cli, "verify") as verify:
            self.switch("wifi", False)
            verify.assert_not_called()
        self.assertIn("déjà active : wifi", self.out.getvalue())
        self.assertEqual(self.run_action.call_count, 2)

    def test_wait_for_wifi(self):
        self.switch("wifi", True, success(),
                    success(interface="wifi", readOK=False, wifi_module=True),
                    success(interface="wifi", readOK=True, wifi_module=False),
                    success(interface="wifi", readOK=True, wifi_module=True))
        self.assertEqual(self.clock.sleep.call_count, 4)
        self.assertIn("Interface active : wifi", self.out.getvalue())

    def test_wifi_timeout(self):
        self.clock.monotonic.side_effect = [0, 1, 4, 45]
        with self.assertRaisesRegex(SystemExit, "non confirmé"):
            self.switch("wifi", True, success(interface="wifi", readOK=False))
        self.assertEqual(self.run_action.call_args.kwargs["timeout"], 41)

    def test_verify_silent_worker(self):
        self.clock.monotonic.side_effect = [0, 39, 42]
        self.run_action.side_effect = cli.subprocess.TimeoutExpired("lecture", 3)
        with self.assertRaisesRegex(SystemExit, "non confirmé"):
            cli.verify({"mode": "usb"}, {"expected": {}, "acknowledged": True})
        self.run_action.assert_called_once_with({"mode": "usb", "action": "verify", "expected": {}}, timeout=3)

    def test_verify_blank_cipher(self):
        self.run_action.return_value = success(verified=True, cipher_unreported=True)
        cli.verify({"mode": "usb"}, {"expected": {"wifi_sta_auth": "WPA2PSK"}, "acknowledged": True})
        self.assertIn("ne précise pas le chiffrement", self.out.getvalue())
        self.assertEqual(self.run_action.call_count, 2)

    def test_ethernet(self):
        self.switch("eth", True, success(interface="eth", readOK=False, wifi_module=False))
        self.assertIn("Interface active : eth", self.out.getvalue())

    def test_verbose_detection_error(self):
        self.run_action.return_value = {"ok": False, "data": {"error": "échec"}, "log": "trace\néchec"}
        with patch.object(sys, "argv", ["tp85tool", "-v", "--list-usb"]):
            with self.assertRaisesRegex(RuntimeError, "échec"):
                cli.main()
        self.run_action.assert_called_once_with({"action": "detect_usb", "verbose": True})
        self.assertEqual(self.err.getvalue(), "trace\n")

    def test_logs(self):
        self.run_action.return_value = {"ok": False, "data": {"error": "échec"}, "log": "trace"}
        for verbose in (False, True):
            with self.assertRaisesRegex(RuntimeError, "échec"):
                cli.call({"verbose": verbose})
        self.run_action.return_value = dict(success(), log="succès")
        cli.call({"verbose": True})
        self.assertEqual(self.err.getvalue(), "trace\nsuccès\n")


if __name__ == "__main__":
    unittest.main()
