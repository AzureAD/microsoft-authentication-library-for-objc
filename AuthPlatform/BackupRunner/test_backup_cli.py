import unittest
from unittest.mock import patch

import authplatform_backup_cli as cli


class BackupCLITests(unittest.TestCase):
    def test_preflight_requires_postgresql_and_dropbox(self):
        good = {
            "status": "ok",
            "postgresql": "connected",
            "dropbox": "authenticated_folder_read",
            "read_only": True,
            "backup_started": False,
        }
        with patch.object(
            cli, "request_json",
            side_effect=[(200, good), (200, {"status": "idle"})],
        ):
            self.assertEqual(cli.preflight("x" * 40), "idle")

    def test_preflight_fails_closed_if_dropbox_is_not_authenticated(self):
        bad = {
            "status": "ok",
            "postgresql": "connected",
            "dropbox": "failed",
            "read_only": True,
            "backup_started": False,
        }
        with patch.object(cli, "request_json", return_value=(200, bad)):
            with self.assertRaises(cli.RunnerError):
                cli.preflight("x" * 40)

    def test_trigger_uses_legacy_compatible_totp_header_argument(self):
        with patch.object(
            cli, "request_json",
            return_value=(202, {"status": "accepted"}),
        ) as request:
            cli.trigger("x" * 40, "123456")
        self.assertEqual(request.call_args.kwargs["totp_code"], "123456")
        self.assertEqual(request.call_args.kwargs["method"], "POST")

    def test_run_requires_explicit_confirmation(self):
        args = type("Args", (), {"confirm_production_export": False})()
        with self.assertRaises(cli.RunnerError):
            cli.command_run(args)

    def test_six_digit_ascii_code_format(self):
        self.assertRegex("001234", r"^[0-9]{6}$")
        self.assertNotRegex("12ab56", r"^[0-9]{6}$")
        self.assertNotRegex("１２３４５６", r"^[0-9]{6}$")


if __name__ == "__main__":
    unittest.main()
