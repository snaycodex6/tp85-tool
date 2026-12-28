"""Test the signed binary on loopback only. No physical printer is addressed."""
import json
import os
from pathlib import Path
import socketserver
import subprocess
import sys
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
MAC_APP = ROOT / "TP85 Tool.app/Contents/MacOS/TP85Tool"
APP = Path(os.environ.get("TP85_TEST_BINARY", MAC_APP)).resolve()
PREFIX = b'\x1b\x1c& V1 '


class Device(socketserver.BaseRequestHandler):
    def handle(self):
        session = self.server
        sock = self.request
        sock.settimeout(4)
        buf = b""
        while True:
            try:
                data = sock.recv(4096)
            except ConnectionResetError:
                if not hasattr(session, "raw_only"):
                    raise
                session.bad = True
                session.closed.set()
                return
            if not data:
                if hasattr(session, "raw_only"):
                    session.closed.set()
                return
            if hasattr(session, "raw_only"):
                session.raw_only.extend(data)
                continue
            buf += data
            if buf.startswith(b"\x10\x04\x01"):
                sock.sendall(b"\x16")
                buf = buf[3:]
            if buf.startswith(b"\x1d\x49\x44"):
                session.received.append("GS I 68")
                frame = getattr(session, "serial_frame", b"_POS8888\x00")
                sock.sendall(frame[:2])
                time.sleep(.04)
                sock.sendall(frame[2:])
                buf = buf[3:]
            while b"\r\n" in buf:
                line, buf = buf.split(b"\r\n", 1)
                if not line.startswith(PREFIX):
                    session.bad = True
                    return
                command = line[len(PREFIX):].decode("ascii")
                session.received.append(command)
                args = command.split('"')
                if args[1] == "close_immediately":
                    return
                if args[0] == "getval ":
                    value = session.values.get(args[1], "")
                elif args[0] == "setval ":
                    value = "OK"
                    session.values[args[1]] = args[3]
                elif args[1] == "wifi_scan":
                    if session.scan_packets is not None:
                        for delay, packet in session.scan_packets:
                            time.sleep(delay)
                            sock.sendall(packet)
                        continue
                    value = "1\tCafe\tWPA2PSK\t-30\r\n2\tLibre\tOPEN\t-50\r\n"
                else:
                    value = "OK"
                data = value.encode("ascii") + b"\x00"
                sock.sendall(data[:3])
                if data[3:]:
                    time.sleep(0.03)
                    sock.sendall(data[3:])


class TestRequest(unittest.TestCase):
    def test_computer_wifi_window_only(self):
        for action in ("computer_wifi_preview", "computer_wifi_apply", "computer_wifi_networks"):
            with self.subTest(action=action):
                result = subprocess.run([str(APP), "--request"], input=json.dumps({"action": action}).encode(),
                                        capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 1)
                reply = json.loads(result.stdout)
                self.assertIs(reply["ok"], False)
                self.assertEqual(reply["data"]["code"], "invalid")
                # A missing destination would also be invalid. Reject the action itself.
                self.assertEqual(reply["data"]["error"], "Action inconnue.")

    def test_request_size(self):
        request = b'{"action":"validate_wifi","ssid":"Cafe","auth":"OPEN"}'
        for size in (len(request), 32768, 32769, 40000):
            with self.subTest(size=size), subprocess.Popen(
                    [str(APP), "--request"], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
                try:
                    process.stdin.write(request[:12])
                    process.stdin.flush()
                    time.sleep(.05)
                    try:
                        process.stdin.write(request.ljust(size)[12:])
                        process.stdin.flush()
                    except BrokenPipeError:
                        if size <= 32769:
                            raise
                    if size <= 32768:
                        process.stdin.close()
                    # Oversize input must fail even while the writer remains open.
                    self.assertEqual(process.wait(timeout=5), int(size > 32768))
                    reply = json.load(process.stdout)
                    self.assertIs(reply["ok"], size <= 32768)
                    if size > 32768:
                        self.assertEqual(reply["data"]["code"], "invalid")
                finally:
                    if process.poll() is None:
                        process.kill()


class TestTCP(unittest.TestCase):
    def setUp(self):
        server = self.server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Device)
        server.values = {"serial_no": "SERIAL-8888", "switch_wifi_eth": "wifi",
                         "wifi_mac": "AC:BC:CC:DC:EE:FF", "wifi_mode": "2",
                         "wifi_ap_name": "AP", "wifi_ap_ip": "192.168.10.1"}
        server.bad = False
        server.scan_packets = None
        server.received = []
        self.worker = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .03}, daemon=True)
        self.worker.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.worker.join()
        self.assertFalse(self.server.bad)

    def call(self, action, ok=True, **extra):
        request = dict(mode="net", ip="127.0.0.1", port=self.server.server_address[1],
                       action=action, verbose=True)
        request.update(extra)
        result = subprocess.run([str(APP), "--request"], input=json.dumps(request).encode(), timeout=12, capture_output=True)
        self.assertEqual(result.returncode, 0 if ok else 1, (result.stderr, result.stdout))
        self.assertNotIn(b"NoLog-12345", result.stdout + result.stderr)
        reply = json.loads(result.stdout)
        self.assertIs(reply["ok"], ok)
        return reply["data"]

    def test_output_only(self):
        self.server.closed = threading.Event()
        self.server.raw_only = bytearray()
        self.assertTrue(self.call("network_port")["port_only"])
        self.assertTrue(self.server.closed.wait(2))
        self.server.closed.clear()
        self.assertEqual(self.server.raw_only, b"")
        result = self.call("receipt_settings", confirmed=True, setting="beep", count=2, duration=3, interval=4)
        self.assertFalse(result["acknowledged"])
        self.assertTrue(self.server.closed.wait(2))
        self.assertEqual(self.server.raw_only, bytes([27,101,1,18,40,65,5,0,97,100,2,3,4]))

    def test_fragmented_status(self):
        status = self.call("status")
        self.assertIs(status["escpos_responsive"], True)
        self.assertEqual(status["serial"], "SERIAL-8888")
        self.assertEqual(status["mode"], "ap")
        self.assertEqual(status["ip"], "192.168.10.1")

    def test_fragmented_scan(self):
        self.assertEqual([x["ssid"] for x in self.call("scan")["networks"]], ["Cafe", "Libre"])

    def test_slow_scan_and_security_formats(self):
        self.server.scan_packets = [
            (0, b"OK\x00No.\tSSID\tSecurity\tRSSI\r\nNo.\tSSID\tAuthMode\tBand\r\n"),
            (1.45, b"1\t  Salon  \tWPA2-"),
            (1.45, b"PSK/AES\t-44\x002\t  Salon  \tWPA2PSK\t-48\r\n"),
            (0.03, b'3,"Cafe, Bar",WPA2/WPA3-Personal,AES\r\n4;Atelier;WPA2-PSK/WPA3-SAE;-50\r\n'),
            (0.03, b"Libre\tOPEN\t-60\r\n5\tWPA3 seul\tWPA3-SAE\tAES\r\n6\tBureau\tWPA2-Enterprise\tAES\r\n"),
            (0.03, b"7\t\tOPEN\t-45\r\n8\tERROR Cafe\t02:00:00:00:00:01\tWPA-PSK/TKIP\x00"),
        ]
        rows = self.call("scan")["networks"]
        self.assertEqual([(r["ssid"], r["security"]) for r in rows], [
            ("  Salon  ", "WPA2PSK"), ("Cafe, Bar", "WPA2PSK"), ("Atelier", "WPA2PSK"), ("Libre", "OPEN"),
            ("WPA3 seul", "WPA3SAE"), ("Bureau", "WPA2ENTERPRISE"), ("ERROR Cafe", "WPAPSK")
        ])
        self.assertEqual(self.server.received.count('do "wifi_scan"'), 1)

    def test_scan_without_final_terminator(self):
        self.server.scan_packets = [(0, b"Liberty\tOPEN\tNONE\r\n1234\tWPA2PSK\t-43\r\n"
                                       b"1\tOPEN\t02:00:00:00:00:01\tWPA2-PSK\r\n"
                                       b"AP1\tAtelier\t[WPA2-PSK-CCMP][ESS]\t-40")]
        rows = self.call("scan")["networks"]
        self.assertEqual([(r["ssid"], r["security"]) for r in rows], [
            ("Liberty", "OPEN"), ("1234", "WPA2PSK"), ("OPEN", "WPA2PSK"), ("Atelier", "WPA2PSK")
        ])

    def test_scan_refused(self):
        self.server.scan_packets = [(0, b"OK\x00FAIL\r\n")]
        self.assertEqual(self.call("scan", False)["code"], "module")

    def test_write_and_read(self):
        receipt = self.call("wifi", confirmed=True, ssid="Pro", password="NoLog-12345", auth="WPA2PSK")
        self.assertTrue(receipt["pending"])
        self.assertTrue(self.call("verify", expected=receipt["expected"])["verified"])
        self.assertEqual(self.server.received.count('do "wifi_update_params"'), 1)
        self.assertFalse(any(x.startswith('getval "wifi_sta_password') for x in self.server.received))

    def test_disconnect(self):
        self.assertEqual(self.call("raw_get", False, name="close_immediately")["code"], "disconnected")

    def test_identity(self):
        self.assertTrue(self.call("identify", serial="SERIAL-8888")["matched"])
        self.assertEqual(self.call("identify", False, serial="another")["code"], "changed")

    def test_escpos_identity(self):
        self.server.values["serial_no"] = ""
        proof = self.call("identify", serial="POS8888X", escpos_serial="POS8888")
        self.assertTrue(proof["matched"])
        self.assertEqual(proof["via"], "escpos")
        self.assertEqual(self.call("identify", False, escpos_serial="POS888")["code"], "changed")
        self.server.serial_frame = b"_POS8888"
        self.assertEqual(self.call("identify", False, escpos_serial="POS8888")["code"], "unverified")
        self.assertEqual(self.server.received, ["GS I 68"] * 3)

    def test_wpa2_blank_cipher(self):
        expected = {"wifi_mode": "1", "wifi_sta_name": "Boutique", "wifi_sta_auth": "WPA2PSK",
                    "wifi_dhcp": "enable", "wifi_sta_encry": "AES"}
        self.server.values.update(expected, wifi_sta_encry="")
        proof = self.call("verify", expected=expected)
        self.assertTrue(proof["cipher_unreported"] and proof["verified"])
        self.server.values["wifi_sta_encry"] = "TKIP"
        proof = self.call("verify", expected=expected)
        self.assertFalse(proof["verified"])
        self.assertEqual(proof["mismatched"], ["wifi_sta_encry"])

    def test_wrong_address(self):
        self.assertEqual(self.call("status", False, port=70000)["code"], "invalid")
        self.assertEqual(self.call("status", False, ip="x.y.1.1")["code"], "invalid")

    def test_cli(self):
        # Point the historical CLI at the selected engine without adding an override in production.
        runner = ("import sys,tp85app,tp85tool; from pathlib import Path; "
                  "tp85app.BINARY=Path(sys.argv.pop(1)); tp85tool.main()")
        result = subprocess.run([sys.executable, "-B", "-c", runner, str(APP), "--ip", "127.0.0.1",
                                 "--port", str(self.server.server_address[1]), "getval", "serial_no"],
                                check=True, capture_output=True, timeout=10, cwd=ROOT)
        self.assertEqual(result.stdout.strip(), b"SERIAL-8888")


if __name__ == "__main__":
    unittest.main(verbosity=2)
