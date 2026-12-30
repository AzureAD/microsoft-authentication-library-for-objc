#!/bin/sh
# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

set -eu

# Single-test runs and Test Without Building can use different Xcode hooks.
if [ "${PLATFORM_NAME:-}" != iphonesimulator ]; then
    exit 0
fi

if [ ! -f "$HOME/aadtests/conf.json" ]; then
    echo "Skipping MFA browser host: ~/aadtests/conf.json is missing."
    exit 0
fi

for python in /Library/Frameworks/Python.framework/Versions/3.11/bin/python3 \
              /opt/homebrew/bin/python3 /usr/local/bin/python3 \
              "$HOME/.venvs/msal-mfa/bin/python" \
              python3; do
    if "$python" -I -c 'import sys, venv, ensurepip; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1; then
        echo "Preparing MFA browser host with $python"
        exec "$python" -I "$(dirname "$0")/host_launcher.py" --xcode
    fi
done

echo "warning: Chromium MFA tests require Python 3.9+ with venv and ensurepip. See MSAL/test/automation/tests/mfa/README.md." >&2
