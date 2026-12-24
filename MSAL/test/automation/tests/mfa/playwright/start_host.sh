#!/bin/sh
# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

set -eu

# Single-test runs and Test Without Building can use different Xcode hooks.
if [ ! -f "$HOME/aadtests/conf.json" ]; then
    echo "Skipping MFA browser host: ~/aadtests/conf.json is missing."
    exit 0
fi

for python in "$HOME/.venvs/msal-mfa/bin/python" \
              /Library/Frameworks/Python.framework/Versions/3.11/bin/python3 \
              python3; do
    if "$python" -I -c 'import playwright.sync_api' >/dev/null 2>&1; then
        echo "Preparing MFA browser host with $python"
        exec "$python" -I "$(dirname "$0")/browser_host.py" --xcode
    fi
done

echo "warning: Chromium MFA tests need Playwright. See MSAL/test/automation/tests/mfa/README.md." >&2
