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

    def generate_configuration(self, pipeline_certificate=None):
        encoded = base64.b64encode(self.original_json.encode("utf-8")).decode("ascii")
        midpoint = len(encoded) // 2
        responses = [
            subprocess.CompletedProcess("az", 0, stdout=json.dumps(part), stderr="")
            for part in (encoded[:midpoint], encoded[midpoint:])
        ]
        environment = {}
        if pipeline_certificate is not None:
            environment["KEYVAULT_CERTIFICATE_DATA"] = pipeline_certificate
        output = io.StringIO()
        original_directory = os.getcwd()
        with tempfile.TemporaryDirectory() as directory:
            try:
                os.chdir(directory)
                with patch.dict(os.environ, environment, clear=True), \
                     patch("subprocess.run", side_effect=responses), \
                     contextlib.redirect_stdout(output):
                    runpy.run_path(str(SCRIPT), run_name="__main__")
                generated = Path("conf.json").read_text(encoding="utf-8")
            finally:
                os.chdir(original_directory)
        for value in (self.configuration["certificate_data"],
                      self.configuration["certificate_password"],
                      pipeline_certificate):
            if value:
                self.assertNotIn(value, output.getvalue())
        self.assertNotIn(self.original_json, output.getvalue())
        return generated

    def test_pipeline_certificate_replaces_json_certificate_and_clears_password(self):
        pipeline_certificate = "synthetic-pipeline-certificate"
        generated = json.loads(self.generate_configuration(pipeline_certificate))
        expected = {
            **self.configuration,
            "certificate_data": pipeline_certificate,
            "certificate_password": "",
        }
        self.assertEqual(expected, generated)

    def test_missing_pipeline_certificate_preserves_original_json(self):
        self.assertEqual(self.original_json, self.generate_configuration())

    def test_empty_pipeline_certificate_preserves_original_json(self):
        self.assertEqual(self.original_json, self.generate_configuration(""))


if __name__ == "__main__":
    unittest.main()
