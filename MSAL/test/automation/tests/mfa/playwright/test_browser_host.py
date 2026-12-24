# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

import unittest

from playwright.sync_api import sync_playwright

from browser_host import (
    EXPIRED, LOGIN, SECURITY, FlowError, PasswordSubmissionError, advance_registration,
    parse_account, read_challenge, registration_details, sign_in,
)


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
