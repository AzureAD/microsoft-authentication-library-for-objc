"""Unit tests for AuthPlatform backup-runner TOTP authentication."""
import base64
import importlib.util
import pathlib
import unittest
from unittest.mock import patch

SERVER_PATH = pathlib.Path(__file__).with_name("server.py")
spec = importlib.util.spec_from_file_location("backup_runner_server", SERVER_PATH)
server = importlib.util.module_from_spec(spec)
with patch("http.server.ThreadingHTTPServer.serve_forever", return_value=None):
    spec.loader.exec_module(server)


class TOTPTests(unittest.TestCase):
    def setUp(self):
        server._last_accepted_totp_counter = -1
        self.secret = base64.b32encode(bytes(range(20))).decode("ascii").rstrip("=")

    def test_accepts_current_code_once(self):
        now = 1_700_000_000
        counter = now // server.TOTP_PERIOD_SECONDS
        code = server.totp_code(self.secret, counter)
        self.assertTrue(server.verify_totp_code(self.secret, code, now=now))
        self.assertFalse(server.verify_totp_code(self.secret, code, now=now))

    def test_accepts_previous_window_for_clock_skew(self):
        now = 1_700_000_000
        counter = now // server.TOTP_PERIOD_SECONDS
        code = server.totp_code(self.secret, counter - 1)
        self.assertTrue(server.verify_totp_code(self.secret, code, now=now))

    def test_rejects_malformed_code(self):
        self.assertFalse(server.verify_totp_code(self.secret, "12ab56", now=1_700_000_000))
        self.assertFalse(server.verify_totp_code(self.secret, "12345", now=1_700_000_000))

    def test_rejects_invalid_or_short_secret(self):
        self.assertFalse(server.verify_totp_code("bad!", "123456", now=1_700_000_000))
        short_secret = base64.b32encode(b"short").decode("ascii").rstrip("=")
        self.assertFalse(server.verify_totp_code(short_secret, "123456", now=1_700_000_000))

    def test_rejects_replayed_or_older_counter(self):
        now = 1_700_000_000
        counter = now // server.TOTP_PERIOD_SECONDS
        current = server.totp_code(self.secret, counter)
        self.assertTrue(server.verify_totp_code(self.secret, current, now=now))
        previous = server.totp_code(self.secret, counter - 1)
        self.assertFalse(server.verify_totp_code(self.secret, previous, now=now))


if __name__ == "__main__":
    unittest.main()
