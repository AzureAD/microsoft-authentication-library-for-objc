# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

import os
from pathlib import Path
import socket
import tempfile
import unittest
from unittest.mock import Mock, patch

from playwright.sync_api import sync_playwright

from browser_host import (
    EXPIRED, LOGIN, SECURITY, FlowError, PasswordSubmissionError, advance_registration,
    main, parse_account, read_challenge, registration_details, serve, sign_in,
)


class BrowserLifecycleTests(unittest.TestCase):
    @patch("browser_host.sys.argv", ["browser_host.py", "--xcode"])
    @patch("browser_host.subprocess.Popen")
    def test_failed_listener_start_does_not_leave_a_stale_socket(self, spawn):
        original_mask = os.umask(0o077)
        self.addCleanup(os.umask, original_mask)
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "host"
            path = directory / "browser.sock"
            with patch("browser_host.SOCKET_DIRECTORY", directory), patch("browser_host.SOCKET_PATH", path):
                with self.assertRaisesRegex(FlowError, "before accepting connections"):
                    main()
            spawn.assert_called_once()
            self.assertFalse(path.exists())

    @patch("browser_host.sync_playwright")
    def test_repeated_scheme_start_does_not_launch_chromium(self, playwright):
        listener = Mock()
        probe, connection = socket.socketpair()
        probe.close()
        listener.accept.side_effect = [(connection, None), TimeoutError()]

        serve(listener)

        playwright.assert_not_called()
        self.assertEqual(connection.fileno(), -1)

    @patch("browser_host.run_flow")
    @patch("browser_host.sync_playwright")
    def test_browser_closes_after_simulator_flow(self, playwright, run_flow):
        listener = Mock()
        client, connection = socket.socketpair()
        self.addCleanup(client.close)
        client.sendall(b"ready\n")
        listener.accept.side_effect = [(connection, None), TimeoutError()]
        launch = playwright.return_value.__enter__.return_value.chromium.launch

        serve(listener)

        launch.assert_called_once_with(headless=False)
        run_flow.assert_called_once_with(connection, launch.return_value.__enter__.return_value)
        launch.return_value.__exit__.assert_called_once()


class AccountConfigurationTests(unittest.TestCase):
    def test_trailing_commas_preserve_quoted_values(self):
        text = r'''{
            "other": [1, 2, ],
            "native_auth": {
                "eeid_mfa_username": "test@example.invalid",
                "eeid_mfa_password": "fixture\",},]",
            },
        }'''
        self.assertEqual(parse_account(text)["eeid_mfa_password"], 'fixture",},]')

    def test_missing_separator_still_fails(self):
        with self.assertRaises(ValueError):
            parse_account('{"native_auth": {"eeid_mfa_username": "test" "eeid_mfa_password": "fixture"}}')


class BrowserHostTests(unittest.TestCase):
    def setUp(self):
        playwright = sync_playwright().start()
        self.addCleanup(playwright.stop)
        browser = playwright.chromium.launch()
        self.addCleanup(browser.close)
        self.page = browser.new_page()
        self.page.route("**/*", lambda route: route.fulfill(content_type="text/html", body="<main></main>"))
        self.page.goto(SECURITY)

    def test_password_step_clicks_sign_in_when_enter_does_nothing(self):
        self.page.goto(LOGIN)
        self.page.set_content("""
            <input type="password" name="passwd">
            <input type="submit" value="Sign in"
                   onclick="if (document.querySelector('input').value) document.body.textContent = 'Submitted'">
        """)
        sign_in(self.page, {"eeid_mfa_password": "fixture"}, password_only=True)
        self.assertTrue(self.page.get_by_text("Submitted").is_visible())

    def test_stalled_password_page_is_not_a_wizard_timeout(self):
        self.page.goto(LOGIN)
        self.page.set_content('<input type="password" name="passwd"><button>Sign in</button>')
        self.page.set_default_timeout(1000)
        with self.assertRaises(PasswordSubmissionError):
            sign_in(self.page, {"eeid_mfa_password": "fixture"}, password_only=True)

    def test_reused_next_waits_for_simulator_registration(self):
        self.page.set_content("""
            <h2>Set up your account</h2>
            <div id="details"></div>
            <button onclick="advance()">Next</button>
            <script>
                let clicks = 0;
                function advance() {
                    if (++clicks === 1) {
                        document.querySelector('h2').textContent = 'Enter the following into Microsoft Authenticator';
                        setTimeout(() => {
                            document.querySelector('#details').innerHTML =
                                '<p>https://mobileappcommunicator.auth.microsoft.com/fixture</p><p>123456</p>';
                        }, 500);
                    } else {
                        document.querySelector('#details').innerHTML = '<p>Authenticator Added</p>';
                    }
                }
            </script>
        """)
        self.assertEqual(registration_details(self.page)["state"], "activation")
        self.assertEqual(self.page.evaluate("clicks"), 1)

        self.assertIsNone(advance_registration(self.page, {}))
        self.assertEqual(self.page.evaluate("clicks"), 2)

    def show_wizard(self, second_result):
        self.page.set_content(f"""
            <section id="start"><button onclick="advance()">Next</button></section>
            <section id="error" hidden><p>{EXPIRED}</p>
                <button onclick="back()">Back</button>
            </section>
            <section id="result" hidden>{second_result}</section>
            <script>
                let attempts = 0;
                function advance() {{
                    document.querySelector('#start').hidden = true;
                    document.querySelector(++attempts === 1 ? '#error' : '#result').hidden = false;
                }}
                function back() {{
                    document.querySelector('#error').hidden = true;
                    document.querySelector('#start').hidden = false;
                }}
            </script>
        """)

    def test_expired_wizard_retries_back_then_next(self):
        self.show_wizard("<h2>Let's try it out</h2><strong>07</strong>")
        self.assertEqual(advance_registration(self.page, {}), "07")

    def test_second_expiration_stops_registration(self):
        self.show_wizard(f"<p>{EXPIRED}</p>")
        with self.assertRaisesRegex(FlowError, "expired twice"):
            advance_registration(self.page, {})

    def test_rejects_ambiguous_challenge(self):
        self.page.set_content("<p>12</p><p>34</p>")
        with self.assertRaisesRegex(FlowError, "Ambiguous"):
            read_challenge(self.page, SECURITY)

    def test_rejects_challenge_on_an_unexpected_origin(self):
        self.page.goto("https://example.invalid")
        self.page.set_content("<p>12</p>")
        with self.assertRaisesRegex(FlowError, "Unexpected browser origin"):
            read_challenge(self.page, SECURITY)
