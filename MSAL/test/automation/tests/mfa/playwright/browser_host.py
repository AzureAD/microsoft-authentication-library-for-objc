# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
from urllib.parse import urlsplit

from playwright.sync_api import Error as PlaywrightError, TimeoutError as PlaywrightTimeout, sync_playwright


CONFIG = Path.home() / "aadtests" / "conf.json"
SOCKET_DIRECTORY = CONFIG.parent / ".mfa-playwright"
SOCKET_PATH = SOCKET_DIRECTORY / "browser.sock"
LOGIN = "https://login.microsoftonline.com"
PORTAL = "https://entra.microsoft.com"
SECURITY = "https://mysignins.microsoft.com"
ACTIVATION_HOST = "mobileappcommunicator.auth.microsoft.com"
PAGE_TIMEOUT = 30_000
ENROLLMENT_TIMEOUT = 300_000
NATIVE_TIMEOUT = 300
XCODE_IDLE_TIMEOUT = 600
STARTUP_TIMEOUT = 10
HOST_READY = b"1"
MAX_COMMAND_BYTES = 32
MAX_NEXT_STEPS = 4
APPROVAL = re.compile(r"approve sign[- ]in request|try it out|enter the number shown in the app", re.I)
EXPIRED = 'The session has expired. Please choose "Back" and try again.'
CONFIRMATION = re.compile(r"^Authenticator Added$", re.I)
NUMBER = re.compile(r"^[0-9]{2}$")
CODE = re.compile(r"^(?:Code:\s*)?([0-9]{6,12})$")
ADDRESS = re.compile(rf"^(?:URL:\s*)?(https://{re.escape(ACTIVATION_HOST)}/\S+)$", re.I)
# Match entire JSON strings first so commas in credentials are never removed.
STRING_OR_TRAILING_COMMA = re.compile(r'"(?:[^"\\]|\\.)*"|,(?=\s*[}\]])')


class FlowError(Exception):
    pass


class PasswordSubmissionError(FlowError):
    pass


def require_origin(page, *origins):
    url = urlsplit(page.url)
    if f"{url.scheme}://{url.netloc}" not in origins:
        raise FlowError("Unexpected browser origin")


def wait_for_one(*choices, timeout=PAGE_TIMEOUT):
    visible = choices[0]
    for locator in choices[1:]:
        visible = visible.or_(locator)
    visible.filter(visible=True).first.wait_for(timeout=timeout)
    for locator in choices:
        if locator.filter(visible=True).first.is_visible():
            return locator
    raise FlowError("Page changed during transition")


def sign_in(page, account, *, password_only=False):
    for field, key in (("loginfmt", "eeid_mfa_username"), ("passwd", "eeid_mfa_password")):
        if password_only and field == "loginfmt":
            continue
        control = page.locator(f'input[name="{field}"]:visible')
        control.wait_for()
        require_origin(page, LOGIN)
        control.fill(account[key])
        if field == "loginfmt":
            control.press("Enter")
            continue

        submit = page.get_by_role("button", name="Sign in", exact=True)
        try:
            submit.wait_for()
            require_origin(page, LOGIN)
            submit.click()
            control.wait_for(state="hidden")
        except PlaywrightTimeout as error:
            raise PasswordSubmissionError("Sign in was unavailable or the password page did not advance") from error


def read_challenge(page, *origins):
    number = page.get_by_text(NUMBER).filter(visible=True)
    number.first.wait_for()
    require_origin(page, *origins)
    if number.count() != 1:
        raise FlowError("Ambiguous approval number")
    value = number.inner_text().strip()
    if not NUMBER.fullmatch(value):
        raise FlowError("Invalid approval number")
    return value


def portal_challenge(page, account):
    page.goto(PORTAL, wait_until="domcontentloaded")
    sign_in(page, account)
    prompt = page.get_by_text(APPROVAL)
    failure = page.get_by_text("trouble verifying your account")
    if wait_for_one(prompt, failure) is failure:
        require_origin(page, LOGIN)
        resend = page.get_by_text("Approve a request on my Microsoft Authenticator app", exact=True)
        if wait_for_one(prompt, resend) is resend:
            resend.click()
            prompt.first.wait_for()
    return read_challenge(page, LOGIN)


def verify_portal(page):
    stay = page.get_by_text("Stay signed in?", exact=True)
    title = page.get_by_text("Microsoft Entra admin center", exact=True)
    if wait_for_one(title, stay) is stay:
        require_origin(page, LOGIN)
        page.get_by_role("button", name="No", exact=True).click()
    page.wait_for_url(f"{PORTAL}/**", wait_until="domcontentloaded")
    title.first.wait_for()
    require_origin(page, PORTAL)


def reset_existing_method(page):
    rows = page.get_by_role("row").filter(has_text="Microsoft Authenticator")
    if not rows.count():
        return
    if rows.count() != 1:
        raise FlowError("Use a dedicated account with at most one Authenticator method")
    require_origin(page, SECURITY)
    rows.get_by_role("button", name=re.compile(r"^Delete(?: Microsoft Authenticator)?$", re.I)).click()
    dialog = page.get_by_role("dialog")
    dialog.get_by_role("button", name=re.compile(r"^(Delete|Yes)$", re.I)).click()
    rows.wait_for(state="detached")


def open_registration(page, account):
    page.goto(f"{SECURITY}/security-info", wait_until="domcontentloaded")
    sign_in(page, account)
    return registration_details(page)


def registration_details(page):
    stay = page.get_by_text("Stay signed in?", exact=True)
    add = page.get_by_text("Add sign-in method", exact=True)
    picker = page.get_by_text(re.compile(r"^(Choose|Select) a method", re.I))
    method = page.get_by_role("button", name=re.compile(r"^(Microsoft Authenticator|Authenticator app)$", re.I))
    other = page.get_by_text(re.compile(r"^(Set up|I want to use) a different authenticator app", re.I))
    show = page.get_by_text("Show QR code", exact=True)
    manual = page.get_by_text(re.compile(r"scan the QR code\?", re.I))
    address = page.get_by_text(ADDRESS)
    qr = page.get_by_text("Scan the QR code to add your account")
    manual_heading = page.get_by_text("Enter the following into Microsoft Authenticator")
    # The wizard reuses Next across screens. Only advance_registration may click it
    # on the activation screen, after XCUITest has verified the registered account.
    activation = address.or_(manual_heading).or_(qr).or_(manual).filter(visible=True)
    setup = page.locator("body").filter(has_not=activation)
    next_button = setup.get_by_role("button", name="Next", exact=True)
    actions = [stay, manual, qr, other, show, method, picker, next_button, add]
    for _ in range(len(actions) + MAX_NEXT_STEPS):
        action = wait_for_one(address, manual_heading, *actions)
        if action is stay:
            require_origin(page, LOGIN)
            page.get_by_role("button", name="No", exact=True).click()
        else:
            require_origin(page, SECURITY, LOGIN)
            if action is address or action is manual_heading:
                break
            if action is qr:
                action = manual
            if action is add:
                reset_existing_method(page)
            if action is next_button:
                headings = setup.get_by_role("heading").all_inner_texts()
                next_button.click()
                actions.remove(next_button)
                if headings:
                    previous = page.get_by_role("heading", name=headings[-1].strip(), exact=True)
                    new_step = setup.filter(has_not=previous).filter(has=page.get_by_role("heading"))
                    next_button = new_step.get_by_role("button", name="Next", exact=True)
                    actions.append(next_button)
                continue
            action.click()
            if action is manual:
                break
        actions.remove(action)
    else:
        raise FlowError("Enrollment wizard did not reach manual setup")

    address.wait_for()
    code = page.get_by_text(CODE).filter(visible=True)
    code.first.wait_for()
    require_origin(page, SECURITY, LOGIN)
    endpoint = ADDRESS.fullmatch(address.inner_text().strip())
    value = CODE.fullmatch(code.inner_text().strip())
    if not endpoint or not value:
        raise FlowError("Invalid manual setup details")
    return {"state": "activation", "url": endpoint[1], "code": value[1]}


def advance_registration(page, account):
    expired = page.get_by_text(EXPIRED)
    confirmed = page.get_by_text(CONFIRMATION)
    prompt = page.get_by_text(APPROVAL)
    username = page.locator('input[name="loginfmt"]:visible')
    password = page.locator('input[name="passwd"]:visible')
    for attempt in range(2):
        require_origin(page, SECURITY, LOGIN)
        if not expired.first.is_visible():
            page.get_by_role("button", name="Next", exact=True).click()
        outcome = wait_for_one(expired, confirmed, prompt, username, password)
        if outcome is username or outcome is password:
            sign_in(page, account, password_only=outcome is password)
            outcome = wait_for_one(expired, confirmed, prompt)
        require_origin(page, SECURITY, LOGIN)
        if outcome is confirmed:
            return None
        if outcome is prompt:
            return read_challenge(page, SECURITY, LOGIN)
        if not attempt:
            page.get_by_role("button", name="Back", exact=True).click()
            expired.first.wait_for(state="hidden")
    raise FlowError("Enrollment session expired twice")


def send(connection, state):
    connection.sendall(json.dumps(state).encode() + b"\n")


def command(stream, *allowed):
    value = stream.readline(MAX_COMMAND_BYTES)
    for name in allowed:
        if value == (name + "\n").encode():
            return name
    raise FlowError("Unexpected test command or disconnected simulator")


def parse_account(text):
    # Foundation's JSONDecoder accepts trailing commas in the shared automation file.
    normalized = STRING_OR_TRAILING_COMMA.sub(lambda match: "" if match[0] == "," else match[0], text)
    account = json.loads(normalized)["native_auth"]
    if not all(isinstance(account[key], str) and account[key].strip()
               for key in ("eeid_mfa_username", "eeid_mfa_password")):
        raise ValueError("Missing test account configuration")
    return account


def run_flow(connection, browser):
    connection.settimeout(NATIVE_TIMEOUT)
    with connection.makefile("rb") as stream:
        command(stream, "ready")
        try:
            account = parse_account(CONFIG.read_text(encoding="utf-8-sig"))
        except (OSError, KeyError, ValueError, TypeError) as error:
            print(f"Invalid conf.json: {type(error).__name__}", flush=True)
            send(connection, {"state": "invalidConfiguration"})
            return
        with browser.new_context(locale="en-US") as context:
            page = context.new_page()
            page.set_default_timeout(PAGE_TIMEOUT)
            send(connection, {"state": "ready"})
            flow = command(stream, "register", "signIn")
            if flow == "register":
                send(connection, open_registration(page, account))
                command(stream, "registered")
                number = advance_registration(page, account)
            else:
                number = portal_challenge(page, account)
            if number is not None:
                send(connection, {"state": "challenge", "number": number})
                command(stream, "approved")
                if flow == "register":
                    page.get_by_text(CONFIRMATION).first.wait_for(timeout=ENROLLMENT_TIMEOUT)
                    require_origin(page, SECURITY, LOGIN)
                else:
                    verify_portal(page)
            send(connection, {"state": "confirmed"})


def serve(listener):
    while True:
        try:
            connection, _ = listener.accept()
        except TimeoutError:
            return
        with connection:
            try:
                # The scheme's liveness probe connects and closes without a test command.
                connection.settimeout(NATIVE_TIMEOUT)
                if not connection.recv(1, socket.MSG_PEEK):
                    continue
                with sync_playwright() as playwright:
                    with playwright.chromium.launch(headless=False) as browser:
                        run_flow(connection, browser)
            except (FlowError, PlaywrightError, OSError, KeyError, ValueError, TypeError) as error:
                # Playwright diagnostics can include typed values and redirect URLs.
                print(str(error) if isinstance(error, FlowError) else type(error).__name__, flush=True)
                try:
                    state = "passwordSubmissionFailed" if isinstance(error, PasswordSubmissionError) else "failed"
                    send(connection, {"state": state})
                except OSError:
                    print("Simulator disconnected.", flush=True)


def main():
    os.umask(0o077)
    inherited = sys.argv[1:2] == ["--listener"]
    if inherited:
        listener = socket.socket(fileno=int(sys.argv[2]))
        listener.settimeout(XCODE_IDLE_TIMEOUT)
    else:
        SOCKET_DIRECTORY.mkdir(mode=0o700, exist_ok=True)
        directory = SOCKET_DIRECTORY.lstat()
        if SOCKET_DIRECTORY.is_symlink() or directory.st_uid != os.getuid() or directory.st_mode & 0o077:
            raise FlowError("The MFA socket directory must be private and owned by the current user")
        if SOCKET_PATH.is_socket():
            with socket.socket(socket.AF_UNIX) as probe:
                probe.settimeout(1)
                try:
                    probe.connect(str(SOCKET_PATH))
                except ConnectionRefusedError:
                    SOCKET_PATH.unlink()
                else:
                    print("Reusing the running MFA browser host.")
                    return
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(SOCKET_PATH))
        listener.listen(1)
    handed_off = False
    try:
        with listener:
            if sys.argv[1:] == ["--xcode"]:
                # Bind before returning to Xcode so the first simulator connection can queue.
                parent, child = socket.socketpair()
                with parent:
                    with child:
                        subprocess.Popen(
                            [sys.executable, "-I", __file__, "--listener", str(listener.fileno()), str(child.fileno())],
                            pass_fds=(listener.fileno(), child.fileno()), start_new_session=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        )
                    parent.settimeout(STARTUP_TIMEOUT)
                    if parent.recv(len(HOST_READY)) != HOST_READY:
                        raise FlowError("MFA browser host exited before accepting connections")
                handed_off = True
                print("MFA browser host is ready.")
                return
            if inherited:
                with socket.socket(fileno=int(sys.argv[3])) as startup:
                    startup.sendall(HOST_READY)
            print("Ready for MFA simulator tests. Stop with Ctrl+C.", flush=True)
            serve(listener)
    finally:
        if not handed_off:
            SOCKET_PATH.unlink(missing_ok=True)
            SOCKET_DIRECTORY.rmdir()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("Stopped MFA browser host.")
