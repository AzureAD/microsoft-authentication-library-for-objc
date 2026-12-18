# Copyright (c) Microsoft Corporation.
# All rights reserved.
#
# This code is licensed under the MIT License.
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and / or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in
# all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
# THE SOFTWARE.

import base64
import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "azure_pipelines/scripts/get_automation_conf_file.py"


class AutomationConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.configuration = {
            "certificate_data": "synthetic-json-certificate",
            "certificate_password": "synthetic-json-password",
            "native_auth": {"client_id": "synthetic-client"},
            "other_settings": ["unchanged", {"enabled": True}],
        }
        self.original_json = json.dumps(self.configuration, indent=4) + "\n"
        self.pipeline_certificate = base64.b64encode(b"synthetic-pipeline-pfx").decode("ascii")
        self.protected_certificate = b"synthetic-protected-pfx"
        self.pem = b"synthetic-private-key"
        self.chain = b"synthetic-certificate-chain"
        self.password = "synthetic-generated-password"

    def generate_configuration(self, pipeline_certificate=None, crypto_responses=None, error=None):
        encoded = base64.b64encode(self.original_json.encode("utf-8")).decode("ascii")
        midpoint = len(encoded) // 2
        responses = [
            subprocess.CompletedProcess("az", 0, stdout=json.dumps(part), stderr="")
            for part in (encoded[:midpoint], encoded[midpoint:])
        ]
        if pipeline_certificate:
            responses.extend(crypto_responses if crypto_responses is not None else [
                subprocess.CompletedProcess("openssl", 0, stdout=self.pem, stderr=b""),
                subprocess.CompletedProcess("openssl", 0, stdout=self.chain, stderr=b""),
                subprocess.CompletedProcess("openssl", 0, stdout=self.protected_certificate, stderr=b""),
            ])
        environment = {}
        if pipeline_certificate is not None:
            environment["KEYVAULT_CERTIFICATE_DATA"] = pipeline_certificate
        output = io.StringIO()
        original_directory = os.getcwd()
        with tempfile.TemporaryDirectory() as directory:
            try:
                os.chdir(directory)
                with patch.dict(os.environ, environment, clear=True), \
                     patch("subprocess.run", side_effect=responses) as run, \
                     patch("secrets.token_urlsafe", return_value=self.password) as generate_password, \
                     contextlib.redirect_stdout(output), \
                     contextlib.redirect_stderr(output):
                    if error:
                        with self.assertRaisesRegex(RuntimeError, error):
                            runpy.run_path(str(SCRIPT), run_name="__main__")
                        self.assertFalse(Path("conf.json").exists())
                        generated = None
                    else:
                        runpy.run_path(str(SCRIPT), run_name="__main__")
                        generated = Path("conf.json").read_text(encoding="utf-8")
                if pipeline_certificate:
                    generate_password.assert_called_once_with(32)
                    parse_call = run.call_args_list[2]
                    self.assertEqual(
                        ["openssl", "pkcs12", "-passin", "pass:", "-nodes", "-nocerts"],
                        parse_call.args[0],
                    )
                    self.assertEqual(base64.b64decode(pipeline_certificate), parse_call.kwargs["input"])
                    if len(run.call_args_list) >= 4:
                        chain_call = run.call_args_list[3]
                        self.assertEqual(
                            ["openssl", "pkcs12", "-passin", "pass:", "-nokeys"],
                            chain_call.args[0],
                        )
                        self.assertEqual(base64.b64decode(pipeline_certificate), chain_call.kwargs["input"])
                    if len(run.call_args_list) == 5:
                        export_call = run.call_args_list[4]
                        self.assertEqual([
                            "openssl", "pkcs12", "-export",
                            "-passout", "env:AUTOMATION_CERTIFICATE_PASSWORD",
                            "-keypbe", "PBE-SHA1-3DES",
                            "-certpbe", "PBE-SHA1-3DES",
                            "-macalg", "sha1",
                        ], export_call.args[0])
                        self.assertEqual(self.pem + self.chain, export_call.kwargs["input"])
                        self.assertEqual(self.password,
                                         export_call.kwargs["env"]["AUTOMATION_CERTIFICATE_PASSWORD"])
                        self.assertNotIn(self.password, export_call.args[0])
                else:
                    self.assertEqual(2, run.call_count)
                    generate_password.assert_not_called()
            finally:
                os.chdir(original_directory)
        for value in (self.configuration["certificate_data"],
                      self.configuration["certificate_password"],
                      pipeline_certificate, self.password, self.pem.decode("ascii")):
            if value:
                self.assertNotIn(value, output.getvalue())
        self.assertNotIn(self.original_json, output.getvalue())
        return generated

    def test_pipeline_certificate_is_reexported_with_matching_nonempty_password(self):
        generated = json.loads(self.generate_configuration(self.pipeline_certificate))
        expected = {
            **self.configuration,
            "certificate_data": base64.b64encode(self.protected_certificate).decode("ascii"),
            "certificate_password": self.password,
        }
        self.assertEqual(expected, generated)

    def test_missing_pipeline_certificate_preserves_original_json(self):
        self.assertEqual(self.original_json, self.generate_configuration())

    def test_empty_pipeline_certificate_preserves_original_json(self):
        self.assertEqual(self.original_json, self.generate_configuration(""))

    def test_crypto_failure_or_empty_output_fails_without_writing_configuration(self):
        for returncode, output in [(1, self.pem), (0, b"")]:
            with self.subTest(stage="parse", returncode=returncode):
                self.generate_configuration(
                    self.pipeline_certificate,
                    [subprocess.CompletedProcess("openssl", returncode, stdout=output, stderr=self.pem)],
                    "Could not decode",
                )
            with self.subTest(stage="export", returncode=returncode):
                self.generate_configuration(
                    self.pipeline_certificate,
                    [
                        subprocess.CompletedProcess("openssl", 0, stdout=self.pem, stderr=b""),
                        subprocess.CompletedProcess("openssl", 0, stdout=self.chain, stderr=b""),
                        subprocess.CompletedProcess("openssl", returncode, stdout=output, stderr=self.pem),
                    ],
                    "Could not password-protect",
                )
            with self.subTest(stage="chain", returncode=returncode):
                self.generate_configuration(
                    self.pipeline_certificate,
                    [
                        subprocess.CompletedProcess("openssl", 0, stdout=self.pem, stderr=b""),
                        subprocess.CompletedProcess("openssl", returncode, stdout=output, stderr=self.pem),
                    ],
                    "Could not decode",
                )


if __name__ == "__main__":
    unittest.main()
