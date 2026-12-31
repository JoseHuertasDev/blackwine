#!/usr/bin/env python3
"""Unit tests for tools/signoff/signoff.py.

Usage: python3 tools/signoff/test_signoff.py
"""
from __future__ import annotations

import importlib.util
import io
import pathlib
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

SPEC = importlib.util.spec_from_file_location("signoff", pathlib.Path(__file__).with_name("signoff.py"))
signoff = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(signoff)


def git(cwd: pathlib.Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()


class TempGitRepo:
    def __init__(self, branch: str = "feat/test"):
        self.path = pathlib.Path(tempfile.mkdtemp())
        git(self.path, "init", "-q", "-b", branch)
        git(self.path, "config", "user.email", "test@example.invalid")
        git(self.path, "config", "user.name", "Test User")
        git(self.path, "remote", "add", "origin", "git@github.com:JoseHuertasDev/blackwine.git")
        (self.path / "README.md").write_text("hello\n")
        git(self.path, "add", "-A")
        git(self.path, "commit", "-qm", "initial")

    def cleanup(self) -> None:
        shutil.rmtree(self.path, ignore_errors=True)


class SignoffPureTests(unittest.TestCase):
    def test_parse_github_repo_formats(self):
        cases = (
            "git@github.com:JoseHuertasDev/blackwine.git",
            "git@github.com:JoseHuertasDev/blackwine",
            "ssh://git@github.com/JoseHuertasDev/blackwine.git",
            "https://github.com/JoseHuertasDev/blackwine.git",
            "https://github.com/JoseHuertasDev/blackwine/",
            "https://x-access-token:tok@github.com/JoseHuertasDev/blackwine.git",
        )
        for url in cases:
            self.assertEqual(signoff.parse_github_repo(url), "JoseHuertasDev/blackwine", url)
        with self.assertRaises(ValueError):
            signoff.parse_github_repo("https://gitlab.com/foo/bar.git")

    def test_truncate_description_enforces_github_limit(self):
        short = "  hello\n   world  "
        self.assertEqual(signoff.truncate_description(short), "hello world")
        long_text = "x" * 200
        truncated = signoff.truncate_description(long_text)
        self.assertEqual(len(truncated), 140)
        self.assertTrue(truncated.endswith("..."))

    def test_build_and_select_checks(self):
        default_checks = signoff.build_checks("/usr/bin/python3", strict_sources=False)
        self.assertEqual([c.name for c in default_checks], ["cleanroom", "docs", "scripts", "telemetry", "swift"])
        self.assertIn("--repo-only", default_checks[0].commands[0])

        strict_checks = signoff.build_checks("/usr/bin/python3", strict_sources=True)
        self.assertIn("--strict-sources", strict_checks[0].commands[0])

        selected = signoff.select_checks(default_checks, ["docs,scripts", "docs"])
        self.assertEqual([c.name for c in selected], ["docs", "scripts"])

        with self.assertRaises(ValueError):
            signoff.select_checks(default_checks, ["does-not-exist"])

    def test_build_status_payload_and_protection_payload(self):
        payload = signoff.build_status_payload(
            state="success",
            context="signoff",
            description="a" * 180,
            target_url="https://example.invalid/run/1",
        )
        self.assertEqual(payload["state"], "success")
        self.assertEqual(payload["context"], "signoff")
        self.assertEqual(len(payload["description"]), 140)
        self.assertEqual(payload["target_url"], "https://example.invalid/run/1")

        with self.assertRaises(ValueError):
            signoff.build_status_payload(state="bogus", context="signoff", description="nope")

        prot = signoff.build_protection_payload(context="signoff", strict=True)
        self.assertEqual(prot, {"strict": True, "checks": [{"context": "signoff", "app_id": -1}]})

    def test_summarize_commit_statuses(self):
        combined = {
            "sha": "a" * 40,
            "state": "success",
            "statuses": [
                {
                    "context": "signoff",
                    "state": "success",
                    "description": "JoseHuertasDev signed off",
                    "creator": {"login": "JoseHuertasDev"},
                    "updated_at": "2026-12-30T18:00:00Z",
                },
                {
                    "context": "other/check",
                    "state": "pending",
                    "description": "running",
                },
            ],
        }
        summary = signoff.summarize_commit_statuses(combined)
        self.assertTrue(summary["signed_off"])
        self.assertEqual(summary["signoff_state"], "success")
        self.assertEqual(summary["creator"], "JoseHuertasDev")
        self.assertEqual(len(summary["other_statuses"]), 1)

        missing = signoff.summarize_commit_statuses({"sha": "b" * 40, "state": "pending", "statuses": []})
        self.assertFalse(missing["signed_off"])
        self.assertEqual(missing["signoff_state"], "missing")

    def test_normalize_argv(self):
        self.assertEqual(signoff.normalize_argv([]), ["sign"])
        self.assertEqual(signoff.normalize_argv(["--dry-run"]), ["sign", "--dry-run"])
        self.assertEqual(signoff.normalize_argv(["--help"]), ["--help"])
        self.assertEqual(signoff.normalize_argv(["run", "--only", "docs"]), ["run", "--only", "docs"])


class SignoffWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.repo = TempGitRepo()
        self.parser = signoff.build_parser()

    def tearDown(self):
        self.repo.cleanup()

    def test_sign_rejects_dirty_working_tree(self):
        (self.repo.path / "dirty.txt").write_text("untracked\n")
        args = self.parser.parse_args(["sign", "--dry-run"])
        stderr = io.StringIO()
        with mock.patch.object(signoff, "run_checks") as run_mock, redirect_stderr(stderr):
            code = signoff.cmd_sign(args, self.repo.path)
        self.assertEqual(code, 1)
        self.assertIn("working tree is not clean", stderr.getvalue())
        run_mock.assert_not_called()

    def test_sign_refuses_direct_push_to_main(self):
        main_repo = TempGitRepo(branch="main")
        self.addCleanup(main_repo.cleanup)
        args = self.parser.parse_args(["sign", "--push"])
        stderr = io.StringIO()
        with mock.patch.object(signoff, "run_checks") as run_mock, redirect_stderr(stderr):
            code = signoff.cmd_sign(args, main_repo.path)
        self.assertEqual(code, 1)
        self.assertIn("protected branch `main`", stderr.getvalue())
        run_mock.assert_not_called()

    def test_sign_posts_commit_status_when_all_checks_pass(self):
        sha = git(self.repo.path, "rev-parse", "HEAD")
        fake_results = [
            signoff.CheckResult("cleanroom", "Cleanroom", True, 0.2),
            signoff.CheckResult("swift", "Swift Build & Tests", True, 3.8),
        ]
        args = self.parser.parse_args(["sign"])
        stdout = io.StringIO()
        with (
            mock.patch.object(signoff, "verify_commit_on_github", return_value=True),
            mock.patch.object(signoff, "run_checks", return_value=(fake_results, 4.0)),
            mock.patch.object(signoff, "detect_actor", return_value="JoseHuertasDev"),
            mock.patch.object(signoff, "gh_api", return_value={"context": "signoff", "state": "success", "description": "ok"}) as api_mock,
            redirect_stdout(stdout),
        ):
            code = signoff.cmd_sign(args, self.repo.path)
        self.assertEqual(code, 0, stdout.getvalue())
        api_mock.assert_called_once()
        endpoint = api_mock.call_args.args[0]
        kwargs = api_mock.call_args.kwargs
        self.assertEqual(endpoint, f"repos/JoseHuertasDev/blackwine/statuses/{sha}")
        self.assertEqual(kwargs["method"], "POST")
        self.assertEqual(kwargs["payload"]["state"], "success")
        self.assertEqual(kwargs["payload"]["context"], "signoff")
        self.assertIn("JoseHuertasDev signed off", kwargs["payload"]["description"])

    def test_sign_does_not_post_when_checks_fail(self):
        fake_results = [
            signoff.CheckResult("cleanroom", "Cleanroom", True, 0.2),
            signoff.CheckResult("swift", "Swift Build & Tests", False, 1.0, ("swift", "test"), 1),
        ]
        args = self.parser.parse_args(["sign"])
        with (
            mock.patch.object(signoff, "verify_commit_on_github", return_value=True),
            mock.patch.object(signoff, "run_checks", return_value=(fake_results, 1.2)),
            mock.patch.object(signoff, "gh_api") as api_mock,
            redirect_stdout(io.StringIO()),
            redirect_stderr(io.StringIO()),
        ):
            code = signoff.cmd_sign(args, self.repo.path)
        self.assertEqual(code, 1)
        api_mock.assert_not_called()

    def test_sign_aborts_if_tree_becomes_dirty_mid_run(self):
        def mutate_and_pass(root, checks, fail_fast=False):
            (root / "sneaky.txt").write_text("changed mid-run\n")
            return [signoff.CheckResult("cleanroom", "Cleanroom", True, 0.1)], 0.1

        args = self.parser.parse_args(["sign"])
        stderr = io.StringIO()
        with (
            mock.patch.object(signoff, "verify_commit_on_github", return_value=True),
            mock.patch.object(signoff, "run_checks", side_effect=mutate_and_pass),
            mock.patch.object(signoff, "gh_api") as api_mock,
            redirect_stdout(io.StringIO()),
            redirect_stderr(stderr),
        ):
            code = signoff.cmd_sign(args, self.repo.path)
        self.assertEqual(code, 1)
        self.assertIn("changed while checks were running", stderr.getvalue())
        api_mock.assert_not_called()

    def test_sign_dry_run_skips_github_calls(self):
        fake_results = [signoff.CheckResult("cleanroom", "Cleanroom", True, 0.1)]
        args = self.parser.parse_args(["sign", "--dry-run"])
        stdout = io.StringIO()
        with (
            mock.patch.object(signoff, "run_checks", return_value=(fake_results, 0.1)),
            mock.patch.object(signoff, "detect_actor", return_value="JoseHuertasDev"),
            mock.patch.object(signoff, "gh_api") as api_mock,
            redirect_stdout(stdout),
        ):
            code = signoff.cmd_sign(args, self.repo.path)
        self.assertEqual(code, 0)
        self.assertIn("[dry-run]", stdout.getvalue())
        api_mock.assert_not_called()


if __name__ == "__main__":
    unittest.main()
