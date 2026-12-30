# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

import base64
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
LOGIN = "https://login.microsoftonline.com"
PORTAL = "https://entra.microsoft.com"
SECURITY = "https://mysignins.microsoft.com"
ACTIVATION_HOST = "mobileappcommunicator.auth.microsoft.com"
PAGE_TIMEOUT = 30_000
ENROLLMENT_TIMEOUT = 300_000
NATIVE_TIMEOUT = 300
CHROMIUM_INSTALL_TIMEOUT = 300
MAX_COMMAND_BYTES = 32
MAX_QR_BASE64_BYTES = 500 * 1024  # Leave room for JSON framing within the 512 KiB response.
MAX_QR_DIMENSION = 1024
MAX_NEXT_STEPS = 4
QR_HEADING = re.compile(r"^Scan the QR code(?: to add your account)?$", re.I)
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


class ManualSetupError(FlowError):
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


def open_registration(page, account, *, use_qr=False):
    page.goto(f"{SECURITY}/security-info", wait_until="domcontentloaded")
    sign_in(page, account)
    return registration_details(page, use_qr=use_qr)


def registration_image(page):
    labelled = page.locator('img[alt*="QR" i], [aria-label*="QR" i]:is(img, canvas, svg)')
    fallback = page.locator('canvas, img[src^="data:image/"]')
    image = wait_for_one(labelled, fallback).filter(visible=True)
    # Visibility alone does not mean a canvas has been painted. Preserve the
    # original pixels rather than resampling dense codes at the CSS display size.
    source = image.evaluate("""async (element, limits) => {
        if (element instanceof HTMLImageElement) {
            await element.decode();
            if (!element.currentSrc.startsWith("data:image/")) return null;
        } else if (element instanceof HTMLCanvasElement) {
            const context = element.getContext("2d");
            if (!context) return null;
            const deadline = performance.now() + 5000;
            while (true) {
                const pixels = context.getImageData(0, 0, element.width, element.height).data;
                if (pixels.some((value, index) => index % 4 === 0 && value < 128 && pixels[index + 3] > 0)) break;
                if (performance.now() >= deadline) throw new Error("QR canvas remained blank");
                await new Promise(requestAnimationFrame);
            }
        } else {
            return null;
        }
        const width = element.naturalWidth || element.width;
        const height = element.naturalHeight || element.height;
        const scale = Math.min(1, limits.dimension / Math.max(width, height));
        if (scale === 1) {
            const original = element.currentSrc || element.toDataURL();
            if (original.startsWith("data:image/png;base64,") && original.length <= limits.bytes) return original;
        }
        // Re-encode oversized PNGs without metadata or display-size interpolation.
        const output = document.createElement("canvas");
        output.width = Math.round(width * scale);
        output.height = Math.round(height * scale);
        const context = output.getContext("2d");
        context.imageSmoothingEnabled = false;
        context.drawImage(element, 0, 0, output.width, output.height);
        return output.toDataURL();
    }""", {"dimension": MAX_QR_DIMENSION, "bytes": MAX_QR_BASE64_BYTES})
    encoded = source.partition(",")[2] if source else base64.b64encode(image.screenshot()).decode("ascii")
    require_origin(page, SECURITY, LOGIN)
    if len(encoded) > MAX_QR_BASE64_BYTES:
        return {"state": "qrImageTooLarge"}
    return {"state": "qrImage", "image": encoded}


def registration_details(page, *, use_qr=False):
    stay = page.get_by_text("Stay signed in?", exact=True)
    add = page.get_by_text("Add sign-in method", exact=True)
    picker = page.get_by_text(re.compile(r"^(Choose|Select) a method", re.I))
    method = page.get_by_role("button", name=re.compile(r"^(Microsoft Authenticator|Authenticator app)$", re.I))
    show = page.get_by_text("Show QR code", exact=True)
    manual = page.get_by_text(re.compile(r"scan\s+the\s+QR\s+code\?", re.I)).filter(visible=True)
    address = page.get_by_text(ADDRESS)
    qr = page.get_by_text(QR_HEADING)
    manual_heading = page.get_by_text("Enter the following into Microsoft Authenticator")
    # The wizard reuses Next across screens. Only advance_registration may click it
    # on the activation screen, after XCUITest has verified the registered account.
    activation = address.or_(manual_heading).or_(qr).or_(manual).filter(visible=True)
    setup = page.locator("body").filter(has_not=activation)
    next_button = setup.get_by_role("button", name="Next", exact=True, disabled=False)
    actions = [stay, manual, qr, show, method, picker, next_button, add]
    for _ in range(len(actions) + MAX_NEXT_STEPS):
        action = wait_for_one(address, manual_heading, *actions)
        if action is stay:
            require_origin(page, LOGIN)
            page.get_by_role("button", name="No", exact=True).click()
        else:
            require_origin(page, SECURITY, LOGIN)
            if action is address or action is manual_heading:
                if use_qr:
                    raise FlowError("Expected QR enrollment, not manual setup")
                break
            if use_qr and (action is qr or action is manual):
                return registration_image(page)
            if action is qr or action is manual:
                try:
                    manual.click()
                except PlaywrightError as error:
                    raise ManualSetupError("Could not open manual setup from the QR screen") from error
                break
            if action is add:
                reset_existing_method(page)
            if action is next_button:
                # Some steps reuse the same button and expose only instruction text, not headings.
                previous = page.locator("body").inner_text()
                # Activation may replace the setup step between selection and click.
                try:
                    next_button.click()
                except PlaywrightTimeout:
                    if activation.first.is_visible():
                        continue
                    raise
                page.wait_for_function(
                    "previous => document.body && document.body.innerText.trim() && document.body.innerText !== previous",
                    arg=previous, timeout=PAGE_TIMEOUT,
                )
                continue
            action.click()
        actions.remove(action)
    else:
        raise FlowError("Enrollment wizard did not reach manual setup")

    code = page.get_by_text(CODE).filter(visible=True)
    try:
        address.wait_for()
        code.first.wait_for()
    except PlaywrightError as error:
        raise ManualSetupError("Manual setup did not expose the activation URL and code") from error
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
            flow = command(stream, "register", "registerQR", "signIn")
            registering = flow in ("register", "registerQR")
            if registering:
                send(connection, open_registration(page, account, use_qr=flow == "registerQR"))
                command(stream, "registered")
                number = advance_registration(page, account)
            else:
                number = portal_challenge(page, account)
            if number is not None:
                send(connection, {"state": "challenge", "number": number})
                command(stream, "approved")
                if registering:
                    page.get_by_text(CONFIRMATION).first.wait_for(timeout=ENROLLMENT_TIMEOUT)
                    require_origin(page, SECURITY, LOGIN)
                else:
                    verify_portal(page)
            send(connection, {"state": "confirmed"})


def run_browser(connection):
    try:
        with sync_playwright() as playwright:
            if not os.access(playwright.chromium.executable_path, os.X_OK):
                send(connection, {"state": "installingChromium"})
                try:
                    subprocess.run(
                        [sys.executable, "-I", "-m", "playwright", "install", "chromium"],
                        timeout=CHROMIUM_INSTALL_TIMEOUT, check=True,
                    )
                except (OSError, subprocess.SubprocessError):
                    send(connection, {"state": "chromiumInstallFailed"})
                    return
            send(connection, {"state": "launchingChromium"})
            with playwright.chromium.launch(headless=False) as browser:
                run_flow(connection, browser)
    except (FlowError, PlaywrightError, OSError, KeyError, ValueError, TypeError) as error:
        # Playwright diagnostics can include typed values and redirect URLs.
        print(str(error) if isinstance(error, FlowError) else type(error).__name__, flush=True)
        if isinstance(error, PasswordSubmissionError):
            state = "passwordSubmissionFailed"
        elif isinstance(error, ManualSetupError):
            state = "manualSetupFailed"
        else:
            state = "failed"
        send(connection, {"state": state})


if __name__ == "__main__":
    with socket.socket(fileno=int(sys.argv[1])) as client:
        run_browser(client)
