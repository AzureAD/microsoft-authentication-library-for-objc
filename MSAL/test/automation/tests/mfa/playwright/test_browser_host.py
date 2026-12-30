# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

from contextlib import ExitStack
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

from playwright.sync_api import sync_playwright

from browser_host import (
    EXPIRED, LOGIN, MAX_QR_BASE64_BYTES, SECURITY, FlowError, ManualSetupError, PasswordSubmissionError, advance_registration,
    parse_account, read_challenge, registration_details, run_browser, sign_in,
)
from host_launcher import SetupError, browser_python, main, remove_owned_socket, serve


class BrowserLifecycleTests(unittest.TestCase):
    @patch("host_launcher.sys.argv", ["host_launcher.py", "--xcode"])
    def test_two_checkouts_keep_independent_listeners_and_browser_files(self):
        original_mask = os.umask(0o077)
        self.addCleanup(os.umask, original_mask)
        with tempfile.TemporaryDirectory(dir="/tmp") as root, ExitStack() as stack:
            home = Path(root)
            (home / "aadtests").mkdir()
            stack.enter_context(patch.object(Path, "home", return_value=home))
            listeners = []

            def inherit_listener(command, *, pass_fds, **kwargs):
                # Keep both real listening sockets open without leaving background processes.
                listener, startup = pass_fds
                listeners.append(stack.enter_context(socket.socket(fileno=os.dup(listener))))
                with socket.socket(fileno=os.dup(startup)) as handshake:
                    handshake.sendall(launcher.HOST_READY)

            launchers = []
            for checkout, version in [("first", "1.2.3"), ("second", "4.5.6")]:
                scripts = home / checkout / "playwright"
                scripts.mkdir(parents=True)
                script = shutil.copy(Path(__file__).with_name("host_launcher.py"), scripts)
                (scripts / "requirements.txt").write_text(f"playwright=={version}\n")
                (scripts / "browser_host.py").write_text(
                    f"import socket, sys\nsocket.socket(fileno=int(sys.argv[1])).sendall(b'{checkout}')\n"
                )
                spec = importlib.util.spec_from_file_location(checkout, script)
                launcher = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(launcher)
                with patch.object(subprocess, "Popen", side_effect=inherit_listener):
                    launcher.main()
                launchers.append((launcher, checkout, version))

            self.assertEqual(len(listeners), 2)
            for listener, (launcher, checkout, version) in zip(listeners, launchers):
                with socket.socket(socket.AF_UNIX) as client, patch.object(launcher, "has_playwright", return_value=True) as installed:
                    client.settimeout(launcher.STARTUP_TIMEOUT)
                    client.connect(str(launcher.SOCKET_PATH))
                    client.sendall(launcher.TEST_READY)
                    single_request = Mock()
                    single_request.accept.side_effect = [listener.accept(), socket.timeout()]
                    launcher.serve(single_request)
                    installed.assert_called_once_with(launcher.EXISTING_PYTHONS[0], version)
                    self.assertEqual(client.recv(64), checkout.encode())

    @patch("host_launcher.STARTUP_TIMEOUT", 0.05)
    @patch("host_launcher.sys.argv", ["host_launcher.py", "--xcode"])
    @patch("host_launcher.subprocess.Popen")
    def test_timeout_reaps_child_before_retry_and_late_cleanup_preserves_retry(self, spawn):
        original_mask = os.umask(0o077)
        self.addCleanup(os.umask, original_mask)
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "host"
            path = directory / "browser.sock"
            delayed = []

            def delay_child(command, **kwargs):
                # Keep the inherited descriptors alive to replay the late child's handshake after retry.
                argv = command[2:]
                argv[2] = str(os.dup(int(argv[2])))
                argv[3] = str(os.dup(int(argv[3])))
                delayed.extend(argv)
                return spawn.return_value

            spawn.side_effect = delay_child
            spawn.return_value.wait.side_effect = lambda **kwargs: self.assertTrue(path.is_socket())
            with patch("host_launcher.SOCKET_DIRECTORY", directory), patch("host_launcher.SOCKET_PATH", path):
                with self.assertRaises(socket.timeout):
                    main()
                spawn.return_value.terminate.assert_called_once()
                spawn.return_value.wait.assert_called_once()
                self.assertFalse(path.exists())

                with socket.socket(socket.AF_UNIX) as retry, socket.socket(socket.AF_UNIX) as probe:
                    retry.bind(str(path))
                    retry.listen(1)
                    with patch("host_launcher.sys.argv", delayed), self.assertRaises((BrokenPipeError, ConnectionResetError)):
                        main()
                    remove_owned_socket((int(delayed[4]), int(delayed[5])))
                    probe.connect(str(path))

    @patch("host_launcher.sys.argv", ["host_launcher.py", "--xcode"])
    @patch("host_launcher.subprocess.Popen")
    def test_failed_listener_start_does_not_leave_a_stale_socket(self, spawn):
        original_mask = os.umask(0o077)
        self.addCleanup(os.umask, original_mask)
        with tempfile.TemporaryDirectory() as root:
            directory = Path(root) / "host"
            path = directory / "browser.sock"
            with patch("host_launcher.SOCKET_DIRECTORY", directory), patch("host_launcher.SOCKET_PATH", path):
                with self.assertRaisesRegex(SetupError, "before accepting connections"):
                    main()
            spawn.assert_called_once()
            self.assertFalse(path.exists())

    @patch("host_launcher.browser_python")
    def test_repeated_scheme_start_does_not_install_playwright(self, provision):
        listener = Mock()
        probe, connection = socket.socketpair()
        probe.close()
        listener.accept.side_effect = [(connection, None), socket.timeout()]

        serve(listener)

        provision.assert_not_called()
        self.assertEqual(connection.fileno(), -1)

    @patch("host_launcher.subprocess.run")
    def test_existing_matching_install_skips_environment_and_pip(self, run):
        existing = Path(__file__)
        connection = Mock()
        run.return_value.returncode = 0
        with patch("host_launcher.EXISTING_PYTHONS", (existing,)):
            self.assertEqual(browser_python(connection), existing)

        connection.sendall.assert_not_called()
        run.assert_called_once()
        pin = Path(__file__).with_name("requirements.txt").read_text().strip()
        self.assertEqual(run.call_args.args[0][-1], pin.split("==")[1])

    @patch("host_launcher.EXISTING_PYTHONS", ())
    @patch("host_launcher.subprocess.run")
    def test_first_use_creates_environment_and_installs_pin(self, run):
        with tempfile.TemporaryDirectory() as root, patch("host_launcher.ENVIRONMENT", Path(root)):
            connection = Mock()
            python = browser_python(connection)

            states = [json.loads(call.args[0])["state"] for call in connection.sendall.call_args_list]
            self.assertEqual(states, ["creatingEnvironment", "installingPlaywright"])
            commands = [call.args[0] for call in run.call_args_list]
            self.assertIn("venv", commands[0])
            self.assertEqual(commands[-1][0], python)
            self.assertIn("--require-virtualenv", commands[-1])
            self.assertEqual(commands[-1][-1], Path(__file__).with_name("requirements.txt").read_text().strip())

    @patch("host_launcher.EXISTING_PYTHONS", ())
    @patch("host_launcher.subprocess.run")
    def test_cached_environment_only_installs_when_version_changes(self, run):
        with tempfile.TemporaryDirectory() as root, patch("host_launcher.ENVIRONMENT", Path(root)):
            (Path(root) / "bin").mkdir()
            (Path(root) / "bin/python").touch()
            (Path(root) / "pyvenv.cfg").touch()
            run.return_value.returncode = 0
            connection = Mock()
            browser_python(connection)
            connection.sendall.assert_not_called()
            self.assertEqual(run.call_count, 1)
            self.assertNotIn("install", run.call_args.args[0])

            run.return_value.returncode = 1
            browser_python(connection)
            connection.sendall.assert_called_once()
            self.assertEqual(json.loads(connection.sendall.call_args.args[0])["state"], "installingPlaywright")
            self.assertIn("install", run.call_args.args[0])

    @patch("browser_host.subprocess.run", side_effect=subprocess.CalledProcessError(1, "playwright"))
    @patch("browser_host.os.access", return_value=False)
    @patch("browser_host.sync_playwright")
    def test_download_failure_is_reported_before_launch(self, playwright, access, install):
        connection = Mock()
        run_browser(connection)

        install.assert_called_once()
        playwright.return_value.__enter__.return_value.chromium.launch.assert_not_called()
        states = [json.loads(call.args[0])["state"] for call in connection.sendall.call_args_list]
        self.assertEqual(states, ["installingChromium", "chromiumInstallFailed"])

    @patch("browser_host.subprocess.run")
    @patch("browser_host.os.access", return_value=True)
    @patch("browser_host.run_flow")
    @patch("browser_host.sync_playwright")
    def test_cached_browser_closes_after_simulator_flow(self, playwright, run_flow, access, install):
        connection = Mock()
        launch = playwright.return_value.__enter__.return_value.chromium.launch

        run_browser(connection)

        install.assert_not_called()
        connection.sendall.assert_called_once()
        self.assertEqual(json.loads(connection.sendall.call_args.args[0])["state"], "launchingChromium")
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

    def test_qr_registration_captures_only_the_image_without_advancing(self):
        self.page.set_content("""
            <h2>Scan the QR code to add your account</h2>
            <canvas width="240" height="240" style="width:120px;height:120px"></canvas>
            <script>
                const canvas = document.querySelector("canvas");
                setTimeout(() => canvas.getContext("2d").fillRect(20, 20, 40, 40), 250);
            </script>
            <button onclick="document.body.textContent = 'Manual'">Can't scan the QR code?</button>
            <button onclick="document.body.textContent = 'Authenticator Added'">Next</button>
        """)

        response = registration_details(self.page, use_qr=True)

        self.assertEqual(response["state"], "qrImage")
        self.assertEqual(self.page.evaluate('canvas.getContext("2d").getImageData(20, 20, 1, 1).data[3]'), 255)
        self.assertEqual(response["image"], self.page.evaluate('canvas.toDataURL().split(",")[1]'))
        self.assertIsNone(advance_registration(self.page, {}))

    def test_oversized_png_is_reencoded_before_socket_transfer(self):
        self.page.set_content("""
            <h2>Scan the QR code to add your account</h2>
            <img alt="QR code">
        """)
        original = self.page.evaluate("""async size => {
            const canvas = document.createElement("canvas");
            canvas.width = canvas.height = 240;
            canvas.getContext("2d").fillRect(20, 20, 40, 40);
            const png = canvas.toDataURL().split(",")[1];
            const image = document.querySelector("img");
            image.src = "data:image/png;base64," + btoa(atob(png) + " ".repeat(size));
            await image.decode();
            return png;
        }""", MAX_QR_BASE64_BYTES)

        response = registration_details(self.page, use_qr=True)

        self.assertEqual(response["image"], original)
        self.assertLessEqual(len(json.dumps(response).encode()) + 1, 512 * 1024)

    def test_qr_registration_never_falls_back_to_manual_details(self):
        self.page.set_content("<h2>Enter the following into Microsoft Authenticator</h2>")
        with self.assertRaisesRegex(FlowError, "Expected QR enrollment"):
            registration_details(self.page, use_qr=True)

    def test_short_qr_heading_blocks_next_until_manual_link_appears(self):
        self.page.set_content("""
            <h2>Scan the QR code</h2>
            <p>Use the Microsoft Authenticator app to scan the QR code.</p>
            <button onclick="document.body.textContent = 'Advanced too early'">Next</button>
            <a hidden href="#" onclick="showDetails(); return false">Can't scan the QR code?</a>
            <script>
                setTimeout(() => document.querySelector('a').hidden = false, 250);
                function showDetails() {
                    document.body.innerHTML =
                        '<p>https://mobileappcommunicator.auth.microsoft.com/fixture</p><p>123456</p>';
                }
            </script>
        """)

        response = registration_details(self.page)

        self.assertEqual(response["state"], "activation")

    def test_disabled_next_during_loading_does_not_block_manual_setup(self):
        self.page.set_content("""
            <button disabled>Next</button>
            <script>
                setTimeout(() => document.body.innerHTML =
                    '<p>https://mobileappcommunicator.auth.microsoft.com/fixture</p><p>123456</p>', 250);
            </script>
        """)

        self.assertEqual(registration_details(self.page)["state"], "activation")

    def test_missing_manual_link_reports_setup_failure(self):
        self.page.set_default_timeout(1000)
        self.page.set_content("<h2>Scan the QR code</h2><button>Next</button>")

        with self.assertRaises(ManualSetupError):
            registration_details(self.page)

    def test_two_headingless_steps_reuse_next_without_advancing_activation(self):
        self.page.set_content("""
            <p id="instruction">Install the app</p>
            <button onclick="advance()">Next</button>
            <script>
                let clicks = 0;
                function advance() {
                    const instruction = document.querySelector('#instruction');
                    if (++clicks === 1) {
                        setTimeout(() => instruction.textContent = 'Open the app', 250);
                    } else if (clicks === 2 && instruction.textContent === 'Open the app') {
                        instruction.textContent = 'Enter the following into Microsoft Authenticator';
                        document.body.insertAdjacentHTML('beforeend',
                            '<p>https://mobileappcommunicator.auth.microsoft.com/fixture</p><p>123456</p>');
                    } else {
                        document.body.textContent = 'Advanced too early';
                    }
                }
            </script>
        """)

        response = registration_details(self.page)

        self.assertEqual(response["state"], "activation")
        self.assertEqual(self.page.evaluate("clicks"), 2)

    def test_reused_next_waits_for_simulator_registration(self):
        self.page.set_content("""
            <h2>Set up your account</h2>
            <a href="#" onclick="document.body.textContent = 'Wrong wizard'">I want to use a different authenticator app</a>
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
