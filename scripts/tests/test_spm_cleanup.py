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

import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


ROOT = Path(__file__).resolve().parents[2]
PIPELINES = ("pr-validation.yml", "visionos-validation.yml")


def step_script(pipeline, marker, step_marker=None):
    text = (ROOT / "azure_pipelines" / pipeline).read_text()
    step = text.split(marker, 1)[1]
    if step_marker:
        step = step.split(step_marker, 1)[1]
    lines = step.split("          script: |\n", 1)[1].splitlines()
    body = []
    for line in lines:
        if line.strip() and not line.startswith("            "):
            break
        body.append(line)
    return textwrap.dedent("\n".join(body))


class SpmCleanupTests(unittest.TestCase):
    def git(self, *args, check=True):
        return subprocess.run(
            ["git", "-C", str(self.checkout), *args],
            env=self.env, check=check, capture_output=True, text=True,
        )

    def fixture(self, directory):
        self.checkout = Path(directory) / "checkout"
        self.remote = Path(directory) / "origin.git"
        self.checkout.mkdir()
        self.env = {
            **os.environ,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_AUTHOR_NAME": "Fixture",
            "GIT_AUTHOR_EMAIL": "fixture@example.invalid",
            "GIT_COMMITTER_NAME": "Fixture",
            "GIT_COMMITTER_EMAIL": "fixture@example.invalid",
        }
        self.git("init", "--quiet")
        self.git("init", "--bare", "--quiet", str(self.remote))
        (self.checkout / "Package.swift").write_text("original package\n")
        self.git("add", "Package.swift")
        self.git("commit", "--quiet", "-m", "source")
        self.source = self.git("rev-parse", "HEAD").stdout.strip()
        self.git("remote", "add", "origin", str(self.remote))
        self.branch = "spm-123-job-1-temp"
        self.git("switch", "--quiet", "-c", self.branch)
        self.env.update({
            "BUILD_SOURCESDIRECTORY": str(self.checkout),
            "BUILD_SOURCEVERSION": self.source,
            "BUILD_SOURCEBRANCHNAME": "merge",
            "BRANCH_NAME": self.branch,
        })

    def cleanup(self, pipeline):
        return subprocess.run(
            ["bash", "-c", step_script(pipeline, "jobName: Validate_SPM_Integration", "displayName: Cleanup")],
            cwd=self.checkout, env=self.env, capture_output=True, text=True,
        )

    def test_failed_build_before_publication_needs_no_remote_temp_branch(self):
        for pipeline in PIPELINES:
            with self.subTest(pipeline=pipeline), tempfile.TemporaryDirectory() as directory:
                self.fixture(directory)
                result = self.cleanup(pipeline)
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertEqual(self.source, self.git("rev-parse", "HEAD").stdout.strip())
                self.assertNotEqual(0, self.git("symbolic-ref", "-q", "HEAD", check=False).returncode)
                self.assertNotEqual(0, self.git("show-ref", "--verify", "refs/heads/" + self.branch,
                                               check=False).returncode)

    def test_interrupted_publication_restores_staged_package_and_archive(self):
        for pipeline in PIPELINES:
            with self.subTest(pipeline=pipeline), tempfile.TemporaryDirectory() as directory:
                self.fixture(directory)
                (self.checkout / "Package.swift").write_text("temporary package\n")
                (self.checkout / "MSAL.zip").write_text("fixture archive\n")
                self.git("add", ".")
                result = self.cleanup(pipeline)
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertEqual("original package\n", (self.checkout / "Package.swift").read_text())
                self.assertFalse((self.checkout / "MSAL.zip").exists())
                self.assertEqual("", self.git("status", "--porcelain").stdout)

    def test_published_package_cleanup_preserves_other_job(self):
        for pipeline in PIPELINES:
            with self.subTest(pipeline=pipeline), tempfile.TemporaryDirectory() as directory:
                self.fixture(directory)
                (self.checkout / "Package.swift").write_text("temporary package\n")
                (self.checkout / "MSAL.zip").write_text("fixture archive\n")
                self.git("add", ".")
                self.git("commit", "--quiet", "-m", "temporary package")
                self.git("push", "--quiet", "origin", self.branch, "HEAD:refs/heads/spm-other-job-temp")
                (self.checkout / "Package.swift").write_text("interrupted edit\n")
                result = self.cleanup(pipeline)
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertEqual("original package\n", (self.checkout / "Package.swift").read_text())
                self.assertFalse((self.checkout / "MSAL.zip").exists())
                self.assertEqual("", self.git("status", "--porcelain").stdout)
                refs = self.git("ls-remote", "--heads", "origin").stdout
                self.assertNotIn("refs/heads/" + self.branch, refs)
                self.assertIn("refs/heads/spm-other-job-temp", refs)

    def test_remote_failure_is_not_reported_as_success(self):
        for pipeline in PIPELINES:
            with self.subTest(pipeline=pipeline), tempfile.TemporaryDirectory() as directory:
                self.fixture(directory)
                self.git("remote", "set-url", "origin", str(Path(directory) / "missing.git"))
                self.assertNotEqual(0, self.cleanup(pipeline).returncode)

    def test_branch_names_differ_between_jobs_and_attempts(self):
        for pipeline in PIPELINES:
            script = step_script(pipeline, "displayName: Set variable BRANCH_NAME")
            names = []
            for job, attempt in (("job-ios", "1"), ("job-visionos", "1"), ("job-ios", "2")):
                result = subprocess.run(
                    ["bash", "-eu", "-c", script],
                    env={**os.environ, "BUILD_BUILDID": "123", "SYSTEM_JOBID": job,
                         "SYSTEM_JOBATTEMPT": attempt, "BUILD_SOURCEBRANCHNAME": "merge",
                         "SOURCE_BRANCH_NAME": "merge"},
                    capture_output=True, text=True, check=True,
                )
                names.append(result.stdout.strip())
            self.assertEqual(3, len(set(names)))


if __name__ == "__main__":
    unittest.main()
