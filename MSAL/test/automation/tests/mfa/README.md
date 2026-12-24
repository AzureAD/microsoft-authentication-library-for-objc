# Entra MFA UI tests

Use a dedicated English-language iOS simulator and a disposable test account.
Registration resets the existing Authenticator method and deletion removes it.
Set `native_auth.eeid_mfa_username` and `native_auth.eeid_mfa_password` in
`~/aadtests/conf.json` on the Mac. Keep that file private and outside the checkout.

## One-time setup (Chromium tests only)

From the repository root, with Python 3.11:

```sh
cd MSAL/test/automation/tests/mfa/playwright
python3 -m venv "$HOME/.venvs/msal-mfa"
source "$HOME/.venvs/msal-mfa/bin/activate"
python -m pip install -r requirements.txt
python -m playwright install chromium
```

Run tests directly in Xcode. The `MSALMfaE2ETests` simulator build phase and
the scheme's Test pre-action start or reuse the same Mac helper. The launcher
waits for the listener to confirm readiness. It looks for Playwright in the virtual environment above,
then the Python.org 3.11 installation, then Xcode's `python3` search path.
No terminal or environment activation is needed after setup. Stop any old
manually started host with Ctrl+C once before switching to automatic startup.

If the host is unavailable, run **Product > Test** with the `MSALMfaSdkSample`
scheme and check **Prepare MFA browser host** in the UI test target's build log
for the chosen interpreter, missing prerequisites, or a startup error.

The helper opens Chromium only when a Chromium test connects, closes the browser
after each test, and exits after 10 idle minutes. It uses a private Unix socket
under `~/aadtests/.mfa-playwright`. Both processes read the same configuration; passwords
are not sent over the socket. Do not enable Playwright debug logs or tracing for
live flows. The host only supports one simulator test at a time.

## Run in Xcode

Select `MSALMfaSdkSample` and choose a column in `MSALMfaE2ETests`. Run registration
then sign-in individually. Both flows share the same account and simulator, so
do not run them in parallel. Each registration replaces the previous enrollment.

| Scenario | Mac Chromium + iOS simulator | Same-device Safari on iOS simulator |
| --- | --- | --- |
| Registration | `testMFARegistrationMacChromium` | `testMFARegistrationSameDeviceSafari` |
| Push sign-in | `testNumberMatchingSignInMacChromium` | `testNumberMatchingSignInSameDeviceSafari` |

The Safari tests open the simulator's standalone Safari app and require unlocked
Private Browsing. They do not need the Mac host. Both flows use XCUITest for the
sample app. Browser selection is fixed by the test name, with no fallback.

Run `testMFADeletion` last. The sample uses embedded Safari for deletion in both
flows. If the simulator is empty, the test first enrolls using standalone Safari.

For offline browser checks, run `python -m unittest test_browser_host` from the
same directory with the virtual environment active. These use local HTML fixtures
and intercept browser requests; they do not require an account or the simulator.
