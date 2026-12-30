# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
# See the LICENSE file in the project root for more information.

"""Standard-library listener. Only a Chromium test may trigger installation."""

import hashlib
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import unicodedata


SCRIPT_DIRECTORY = Path(__file__).resolve().parent
# Match MFAPlaywright.socketName without putting a full checkout path in sun_path.
SOCKET_KEY_BYTES = 12
SOCKET_KEY = hashlib.sha256(unicodedata.normalize("NFC", str(SCRIPT_DIRECTORY)).encode()).digest()[:SOCKET_KEY_BYTES].hex()
SOCKET_DIRECTORY = Path.home() / "aadtests" / ".mfa-playwright"
SOCKET_PATH = SOCKET_DIRECTORY / f"{SOCKET_KEY}.sock"
REQUIREMENTS = SCRIPT_DIRECTORY / "requirements.txt"
BROWSER_HOST = SCRIPT_DIRECTORY / "browser_host.py"
ENVIRONMENT = Path.home() / ".venvs" / "msal-mfa-xcode" / f"{sys.version_info.major}.{sys.version_info.minor}"
EXISTING_PYTHONS = (Path(sys.executable), Path.home() / ".venvs" / "msal-mfa" / "bin" / "python")
XCODE_IDLE_TIMEOUT = 600
STARTUP_TIMEOUT = 10
HOST_READY = b"1"
TEST_READY = b"ready\n"
VENV_TIMEOUT = 45
PACKAGE_TIMEOUT = 120


class SetupError(Exception):
    pass


def has_playwright(python, version):
    check = (
        "import sys, playwright.sync_api; from importlib.metadata import version; "
        "sys.exit(version('playwright') != sys.argv[1])"
    )
    result = subprocess.run([python, "-I", "-c", check, version], timeout=STARTUP_TIMEOUT)
    return result.returncode == 0


def send_state(connection, state):
    connection.sendall(json.dumps({"state": state}).encode() + b"\n")


def browser_python(connection):
    pin = REQUIREMENTS.read_text(encoding="utf-8").strip()
    if not re.fullmatch(r"playwright==[0-9]+\.[0-9]+\.[0-9]+", pin):
        raise SetupError("invalidPlaywrightPin")
    version = pin.split("==")[1]
    for candidate in EXISTING_PYTHONS:
        if candidate.is_file() and has_playwright(candidate, version):
            return candidate

    python = ENVIRONMENT / "bin" / "python"
    if python.is_file() and (ENVIRONMENT / "pyvenv.cfg").is_file():
        if has_playwright(python, version):
            return python
    else:
        send_state(connection, "creatingEnvironment")
        try:
            subprocess.run([sys.executable, "-I", "-m", "venv", ENVIRONMENT], check=True, timeout=VENV_TIMEOUT)
        except (OSError, subprocess.SubprocessError) as error:
            raise SetupError("environmentCreationFailed") from error

    send_state(connection, "installingPlaywright")
    try:
        subprocess.run(
            [python, "-I", "-m", "pip", "--require-virtualenv", "--disable-pip-version-check",
             "--no-input", "install", pin],
            check=True, timeout=PACKAGE_TIMEOUT,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise SetupError("playwrightInstallFailed") from error
    return python


def serve(listener):
    while True:
        try:
            connection, _ = listener.accept()
        except socket.timeout:
            return
        with connection:
            try:
                connection.settimeout(STARTUP_TIMEOUT)
                with connection.makefile("rb") as stream:
                    # The live scheme's Build and Test pre-actions also connect as liveness probes.
                    if stream.readline(len(TEST_READY)) != TEST_READY:
                        continue
                python = browser_python(connection)
                subprocess.run(
                    [python, "-I", BROWSER_HOST, str(connection.fileno())],
                    pass_fds=(connection.fileno(),), check=True,
                )
            except (SetupError, OSError, subprocess.SubprocessError) as error:
                state = str(error) if isinstance(error, SetupError) else "browserHostStartupFailed"
                try:
                    send_state(connection, state)
                except OSError:
                    print("Simulator disconnected during setup.", flush=True)


def remove_owned_socket(identity):
    try:
        current = SOCKET_PATH.lstat()
        if (current.st_dev, current.st_ino) == identity:
            SOCKET_PATH.unlink()
    except FileNotFoundError:
        pass


def main():
    os.umask(0o077)
    inherited = sys.argv[1:2] == ["--listener"]
    if inherited:
        listener = socket.socket(fileno=int(sys.argv[2]))
        listener.settimeout(XCODE_IDLE_TIMEOUT)
        identity = (int(sys.argv[4]), int(sys.argv[5]))
    else:
        SOCKET_DIRECTORY.mkdir(mode=0o700, exist_ok=True)
        directory = SOCKET_DIRECTORY.lstat()
        if SOCKET_DIRECTORY.is_symlink() or directory.st_uid != os.getuid() or directory.st_mode & 0o077:
            raise SetupError("The MFA socket directory must be private and owned by the current user")
        if SOCKET_PATH.is_socket():
            previous = SOCKET_PATH.lstat()
            with socket.socket(socket.AF_UNIX) as probe:
                probe.settimeout(1)
                try:
                    probe.connect(str(SOCKET_PATH))
                except ConnectionRefusedError:
                    remove_owned_socket((previous.st_dev, previous.st_ino))
                else:
                    print("Reusing the running MFA browser host.")
                    return
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(SOCKET_PATH))
        bound = SOCKET_PATH.lstat()
        identity = (bound.st_dev, bound.st_ino)
        listener.listen(1)
    # The parent owns cleanup until the child has acknowledged readiness.
    owns_path = not inherited
    try:
        with listener:
            if sys.argv[1:] == ["--xcode"]:
                # Bind before returning to Xcode so the first simulator connection can queue.
                parent, child = socket.socketpair()
                with parent:
                    with child:
                        process = subprocess.Popen(
                            [sys.executable, "-I", __file__, "--listener", str(listener.fileno()), str(child.fileno()),
                             str(identity[0]), str(identity[1])],
                            pass_fds=(listener.fileno(), child.fileno()), start_new_session=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                        )
                    try:
                        parent.settimeout(STARTUP_TIMEOUT)
                        if parent.recv(len(HOST_READY)) != HOST_READY:
                            raise SetupError("MFA browser host exited before accepting connections")
                        owns_path = False
                    finally:
                        if owns_path:
                            process.terminate()
                            try:
                                process.wait(timeout=STARTUP_TIMEOUT)
                            except subprocess.TimeoutExpired:
                                process.kill()
                                process.wait()
                print("MFA browser host is ready.")
                return
            if inherited:
                with socket.socket(fileno=int(sys.argv[3])) as startup:
                    startup.sendall(HOST_READY)
                    owns_path = True
            serve(listener)
    finally:
        if owns_path:
            remove_owned_socket(identity)


if __name__ == "__main__":
    main()
