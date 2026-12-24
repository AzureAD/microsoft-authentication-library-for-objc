# Entra MFA UI tests

Use a dedicated English-language iOS simulator and a disposable test account.
Registration resets the existing Authenticator method and deletion removes it.
Set `native_auth.eeid_mfa_username` and `native_auth.eeid_mfa_password` in
`~/aadtests/conf.json` on the Mac. Keep that file private and outside the checkout.

## Automatic setup (Chromium tests only)

Run the tests directly in Xcode. The Mac needs Python 3.9 or newer with `venv`
and `ensurepip` (Python 3.11 recommended). No manual Playwright installation,
terminal session, or environment activation is required.

The `MSALMfaE2ETests` simulator build phase and the scheme's Test pre-action
start or reuse a Python listener. Neither hook installs packages. Only a
Chromium test's startup request triggers setup:

1. Reuse Playwright from the launcher's Python or `~/.venvs/msal-mfa` if it
   imports successfully and matches the exact pin in `playwright/requirements.txt`.
2. Otherwise, reuse or create `~/.venvs/msal-mfa-xcode/<major.minor>` and install
   the pin there only if needed. Existing external environments are never modified.
3. Download Chromium if Playwright's matching executable is not cached.

The Xcode test log shows each setup step as it starts: checking Playwright,
creating the Python environment, installing Playwright, downloading Chromium,
and launching the browser. Cached steps are skipped. Only missing packages or
browser downloads need network access. If setup fails, correct the issue
reported in Xcode and rerun the test. Safari and model tests do not trigger downloads.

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

For offline browser checks, use the Python interpreter with Playwright installed.
For example, with the managed Python 3.11 environment, run the following from
this README's directory. The checks use
local HTML fixtures and intercept browser requests; they do not require an
account or the simulator.

```sh
cd playwright
"$HOME/.venvs/msal-mfa-xcode/3.11/bin/python" -m unittest test_browser_host
```
