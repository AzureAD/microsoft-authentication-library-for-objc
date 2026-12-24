# Entra MFA UI tests

Use a dedicated English-language iOS simulator and a disposable test account.
Registration resets the existing Authenticator method and deletion removes it.
Set `native_auth.eeid_mfa_username` and `native_auth.eeid_mfa_password` in
`~/aadtests/conf.json` on the Mac. Keep that file private and outside the checkout.

## Start the Mac browser

From the repository root, with Python 3.11:

```sh
cd MSAL/test/automation/tests/mfa/playwright
python3 -m venv "$HOME/.venvs/msal-mfa"
source "$HOME/.venvs/msal-mfa/bin/activate"
python -m pip install -r requirements.txt
python -m playwright install chromium
python browser_host.py
```

Leave the terminal open at `Ready for MFA simulator tests`. On subsequent runs,
activate the environment and start `browser_host.py` again. Stop it with Ctrl+C.
The host uses a private Unix socket under `~/aadtests/.mfa-playwright` and a fresh
Chromium context per test. Both processes read the same configuration; passwords
are not sent over the socket. Do not enable Playwright debug logs or tracing for
live flows. The host only supports one simulator test at a time.

## Run in Xcode

Select `MSALMfaSdkSample` and run these `MSALMfaE2ETests` cases individually in order:

1. `testMFARegistration`: Playwright drives Security info. XCUITest enters the
   activation details in the sample, handles number matching and verifies persistence.
2. `testNumberMatchingSignIn`: Playwright opens Entra and checks the landing page
   after XCUITest approves the matching request in the sample.
3. `testMFADeletion`: XCUITest drives the entire flow, including embedded Safari.
   If the simulator is empty, its enrollment prerequisite uses Safari Private Browsing.

The scheme enables `MSAL_MFA_PLAYWRIGHT=1` for tests. Uncheck it under **Edit
Scheme > Test > Arguments** to use the original Safari-only browser automation
with unlocked Private Browsing. There is no automatic fallback after a failure.
No SDK, app runtime, or pipeline depends on Playwright.

For offline browser checks, run `python -m unittest test_browser_host` from the
same directory with the virtual environment active. These use local HTML fixtures
and intercept browser requests; they do not require an account or the simulator.
