# Entra MFA UI tests

**Offline (default):** In `MSAL.xcworkspace`, select `MSALMfaSdkSample` and use
**Product > Test** to run the sample model and automation helper tests. This
does not start the browser host or use a configured account.

**Live (opt-in):** Select `MSALMfaE2ETests` only with a dedicated English-language
iOS simulator and a disposable test account. Registration resets the existing
Authenticator method and deletion removes it. On first registration, the test
allows notifications for MFA Sample if iOS prompts. It does not change a prior
denial; enable notifications in Settings before retrying. The live test classes require the
scheme's `MSAL_MFA_LIVE_TESTS=YES` setting even when selected individually.
Set `native_auth.eeid_mfa_username` and `native_auth.eeid_mfa_password` in
`~/aadtests/conf.json` on the Mac. Keep that file private and outside the checkout.

## Automatic setup (Chromium tests only)

Run the tests directly in Xcode. The Mac needs Python 3.9 or newer with `venv`
and `ensurepip` (Python 3.11 recommended). No manual Playwright installation,
terminal session, or environment activation is required.

The `MSALMfaE2ETests` scheme's Build and Test pre-actions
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

If the host is unavailable, run **Product > Build For > Testing** with the
`MSALMfaE2ETests` scheme and check **Prepare MFA browser host** in the build log
for the chosen interpreter, missing prerequisites, or a startup error.

The helper opens Chromium only when a Chromium test connects, closes the browser
after each test, and exits after 10 idle minutes. It uses a private Unix socket
under `~/aadtests/.mfa-playwright`. The socket name is derived from the resolved
Playwright script directory so each checkout uses its own listener, browser script,
and dependency pin. Both processes read the same configuration; passwords
are not sent over the socket. Do not enable Playwright debug logs or tracing for
live flows. The host only supports one simulator test at a time.

## Run in Xcode

Select the `MSALMfaE2ETests` scheme and choose a column below. Run registration
then sign-in individually. Both flows share the same account and simulator, so
do not run them in parallel. Each registration replaces the previous enrollment.

| Scenario | Mac Chromium + iOS simulator | Same-device Safari on iOS simulator |
| --- | --- | --- |
| Manual registration | `testMFARegistrationMacChromium` | `testMFARegistrationSameDeviceSafari` |
| QR deep-link registration | `testMFARegistrationQRCodeMacChromium` | Not applicable |
| Push sign-in | `testNumberMatchingSignInMacChromium` | `testNumberMatchingSignInSameDeviceSafari` |

For QR registration, use a dedicated simulator with no other `phonefactor` handler.
Playwright captures the QR image in memory and the test runner decodes it using
Core Image's software renderer. To check decoding without changing enrollment,
run `MFAAutomationHelperTests/testQRRegistrationPreservesTheOriginalLinkAndRejectsOtherRoutes`.

For HTTPS QR codes, the test **simulates Universal Link delivery**, not iOS domain
association. The simulator's App ID prefix differs from the one on the login site.
The test opens a one-use TCP listener on IPv4 loopback and passes only its
temporary port and a random nonce to the Debug simulator sample. After account
restoration, the sample sends the nonce. The runner checks it before returning
the original HTTPS URL and closing the connection. The sample uses the same
handler as `.onOpenURL`, without a Paste button, clipboard access, or persistent
storage for the link. Legacy
`phonefactor://activate_account` links still go through iOS scheme routing.

Both paths confirm **Add account** and check real registration, number matching,
Entra confirmation, and persistence. Neither uses camera hardware or falls back
to manual registration. Do not attach the QR image or activation URL to reports.

The Safari tests open the simulator's standalone Safari app and require unlocked
Private Browsing. They do not need the Mac host. Close existing private sessions
before starting. Safari resets
only the configured registration through the sample, never through the portal's
Delete button. If a method exists only on the server, clean it up separately.
Safari declines “Stay signed in?” on the verified login host. Both browsers
stay in the Microsoft Authenticator push wizard rather than choosing another app.

Run `testMFADeletion` last. The sample uses embedded Safari for deletion in both
flows. The test checks the browser address or the Safari sheet's read-only title
and requires HTTPS or an explicit secure indicator in the same browser row.
It checks SafariViewService first and excludes web content and the keyboard.
`unverifiedEmbeddedOrigin` reports missing or ambiguous controls. For a single
title, `unverifiedEmbeddedTitle` reports only label and value categories and
whether a secure icon was recognized. A bare host is not proof of HTTPS.
If the simulator is empty, the test first enrolls
using standalone Safari.

For offline browser checks, use the Python interpreter with Playwright installed.
For example, with the managed Python 3.11 environment, run the following from
this README's directory. The checks use
local HTML fixtures and intercept browser requests; they do not require an
account or the simulator.

```sh
cd playwright
"$HOME/.venvs/msal-mfa-xcode/3.11/bin/python" -m unittest test_browser_host
```
