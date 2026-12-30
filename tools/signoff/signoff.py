#!/usr/bin/env python3
"""Local CI runner and GitHub commit-status signoff for BlackWine.

Runs BlackWine's verification suite locally on Apple Silicon and posts a
`signoff` commit status to GitHub via `gh api` (wire-compatible with
`basecamp/gh-signoff`), avoiding dependence on hosted GitHub Actions runners.

Usage:
  zsh scripts/signoff.sh [sign] [--push] [--strict-sources] [--dry-run]
  zsh scripts/signoff.sh run [--only cleanroom,docs,scripts,telemetry,swift]
  zsh scripts/signoff.sh status [REF]
  zsh scripts/signoff.sh fail [REASON] [--commit REF]
  zsh scripts/signoff.sh protection show [--branch main]
  zsh scripts/signoff.sh protection apply [--branch main] [--yes]
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Sequence

DEFAULT_CONTEXT = os.environ.get("BLACKWINE_SIGNOFF_CONTEXT") or "signoff"
MAX_DESCRIPTION_LEN = 140
GITHUB_ACTIONS_APP_ID = 15368
PROTECTED_BRANCHES = frozenset({"main", "master"})
KNOWN_SUBCOMMANDS = frozenset({"sign", "run", "status", "fail", "protection"})


@dataclasses.dataclass(frozen=True)
class CheckSpec:
    name: str
    title: str
    commands: tuple[tuple[str, ...], ...]


@dataclasses.dataclass(frozen=True)
class CheckResult:
    name: str
    title: str
    passed: bool
    elapsed_seconds: float
    failed_command: tuple[str, ...] | None = None
    exit_code: int = 0


def repo_root(start: Path | None = None) -> Path:
    base = start or Path(__file__).resolve().parents[2]
    proc = subprocess.run(
        ["git", "-C", str(base), "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return Path(proc.stdout.strip()).resolve()
    return base.resolve()


def parse_github_repo(remote_url: str) -> str:
    """Extract `owner/repo` from a GitHub HTTPS or SSH remote URL."""
    url = remote_url.strip()
    patterns = (
        r"^git@github\.com:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?$",
        r"^ssh://git@github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?$",
        r"^https?://(?:[^@/]+@)?github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?$",
    )
    for pattern in patterns:
        match = re.match(pattern, url)
        if match:
            return match.group(1)
    raise ValueError(f"Could not parse GitHub owner/repo from remote URL: {remote_url!r}")


def detect_github_repo(root: Path, explicit: str | None = None) -> str:
    if explicit:
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", explicit):
            raise SystemExit(f"signoff: invalid --repo value: {explicit!r} (expected owner/repo)")
        return explicit
    proc = subprocess.run(
        ["git", "-C", str(root), "remote", "get-url", "origin"],
        capture_output=True,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        try:
            return parse_github_repo(proc.stdout.strip())
        except ValueError:
            pass
    gh = subprocess.run(
        ["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"],
        cwd=root,
        capture_output=True,
        text=True,
    )
    if gh.returncode == 0 and gh.stdout.strip():
        return gh.stdout.strip()
    raise SystemExit("signoff: could not determine GitHub repository (pass --repo owner/repo)")


def build_checks(python_exe: str | None = None, strict_sources: bool = False) -> tuple[CheckSpec, ...]:
    py = python_exe or sys.executable
    cleanroom_flag = "--strict-sources" if strict_sources else "--repo-only"
    return (
        CheckSpec(
            name="cleanroom",
            title="Cleanroom",
            commands=(("zsh", "tools/cleanroom/check.sh", cleanroom_flag),),
        ),
        CheckSpec(
            name="docs",
            title="Docs Map, Links & Tests",
            commands=(
                (py, "tools/docs/links.py", "--map"),
                (py, "tools/docs/links.py"),
                (py, "tools/docs/test_links.py"),
            ),
        ),
        CheckSpec(
            name="scripts",
            title="Script & Signoff Tests",
            commands=(
                (py, "scripts/test_publish_beta.py"),
                (py, "tools/signoff/test_signoff.py"),
            ),
        ),
        CheckSpec(
            name="telemetry",
            title="Telemetry Worker Tests",
            commands=(("node", "--test", "server/telemetry/worker.test.mjs"),),
        ),
        CheckSpec(
            name="swift",
            title="Swift Build & Tests",
            commands=(("swift", "test", "--package-path", "app"),),
        ),
    )


def select_checks(all_checks: Sequence[CheckSpec], only: Sequence[str] | None) -> tuple[CheckSpec, ...]:
    if not only:
        return tuple(all_checks)
    requested: list[str] = []
    for item in only:
        for part in item.split(","):
            name = part.strip().lower()
            if name:
                requested.append(name)
    by_name = {c.name: c for c in all_checks}
    unknown = [name for name in requested if name not in by_name]
    if unknown:
        valid = ", ".join(c.name for c in all_checks)
        raise ValueError(f"Unknown check(s): {', '.join(unknown)}. Valid checks: {valid}")
    seen: set[str] = set()
    selected: list[CheckSpec] = []
    for name in requested:
        if name not in seen:
            seen.add(name)
            selected.append(by_name[name])
    return tuple(selected)


def truncate_description(text: str, limit: int = MAX_DESCRIPTION_LEN) -> str:
    collapsed = " ".join(text.split())
    if len(collapsed) <= limit:
        return collapsed
    if limit <= 3:
        return collapsed[:limit]
    return collapsed[: limit - 3].rstrip() + "..."


def build_success_description(
    actor: str,
    results: Sequence[CheckResult],
    total_seconds: float,
    arch: str | None = None,
) -> str:
    machine = arch or platform.machine() or "local"
    names = ", ".join(r.name for r in results)
    msg = f"{actor} signed off ({names}; {total_seconds:.1f}s on {machine})"
    return truncate_description(msg)


def build_failure_description(actor: str, reason: str) -> str:
    text = reason.strip() or "local check failed"
    return truncate_description(f"{actor}: {text}")


def build_status_payload(
    *,
    state: str,
    context: str,
    description: str,
    target_url: str | None = None,
) -> dict[str, str]:
    if state not in ("error", "failure", "pending", "success"):
        raise ValueError(f"Invalid GitHub commit status state: {state!r}")
    payload = {
        "state": state,
        "context": context,
        "description": truncate_description(description),
    }
    if target_url:
        payload["target_url"] = target_url
    return payload


def build_protection_payload(
    *,
    context: str = DEFAULT_CONTEXT,
    strict: bool = True,
    keep_checks: Sequence[dict] = (),
) -> dict:
    checks: list[dict] = []
    seen: set[str] = set()
    for check in keep_checks:
        ctx = check.get("context")
        if ctx and ctx not in seen and ctx != context:
            seen.add(ctx)
            entry = {"context": ctx}
            if check.get("app_id") is not None:
                entry["app_id"] = check["app_id"]
            checks.append(entry)
    checks.append({"context": context, "app_id": -1})
    return {"strict": bool(strict), "checks": checks}


def summarize_commit_statuses(combined_status: dict, context: str = DEFAULT_CONTEXT) -> dict:
    statuses = combined_status.get("statuses") or []
    matching = next((s for s in statuses if s.get("context") == context), None)
    return {
        "sha": combined_status.get("sha", ""),
        "overall_state": combined_status.get("state", "pending"),
        "context": context,
        "signed_off": bool(matching and matching.get("state") == "success"),
        "signoff_state": matching.get("state") if matching else "missing",
        "description": matching.get("description", "") if matching else "",
        "creator": ((matching.get("creator") or {}).get("login") or "") if matching else "",
        "updated_at": matching.get("updated_at", "") if matching else "",
        "other_statuses": [
            {
                "context": s.get("context", ""),
                "state": s.get("state", ""),
                "description": s.get("description", ""),
            }
            for s in statuses
            if s.get("context") != context
        ],
    }


def git_read(root: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", "-C", str(root), *args],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip()
        raise SystemExit(f"signoff: git {' '.join(args)} failed: {detail}")
    return proc.stdout.strip()


def working_tree_dirty(root: Path) -> str:
    proc = subprocess.run(
        ["git", "-C", str(root), "status", "--porcelain"],
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout.strip()


def current_branch(root: Path) -> str:
    proc = subprocess.run(
        ["git", "-C", str(root), "symbolic-ref", "--quiet", "--short", "HEAD"],
        capture_output=True,
        text=True,
    )
    return proc.stdout.strip() if proc.returncode == 0 else ""


def require_gh() -> None:
    if shutil.which("gh") is None:
        raise SystemExit("signoff: `gh` CLI is required (brew install gh && gh auth login)")


def gh_api(
    endpoint: str,
    *,
    method: str = "GET",
    payload: dict | None = None,
    root: Path | None = None,
) -> dict:
    require_gh()
    cmd = ["gh", "api", "--method", method, endpoint]
    input_text = None
    if payload is not None:
        cmd.extend(["--input", "-"])
        input_text = json.dumps(payload)
    proc = subprocess.run(
        cmd,
        cwd=root,
        input=input_text,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip()
        raise RuntimeError(f"gh api {method} {endpoint} failed: {detail}")
    return json.loads(proc.stdout) if proc.stdout.strip() else {}


def detect_actor(root: Path) -> str:
    if shutil.which("gh") is not None:
        proc = subprocess.run(
            ["gh", "api", "user", "--jq", ".login"],
            cwd=root,
            capture_output=True,
            text=True,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    proc = subprocess.run(
        ["git", "-C", str(root), "config", "user.name"],
        capture_output=True,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip()
    return os.environ.get("USER") or "local"


def default_target_url(root: Path, explicit: str | None) -> str | None:
    if explicit:
        return explicit
    proc = subprocess.run(
        ["git", "-C", str(root), "config", "--get", "signoff.url"],
        capture_output=True,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip()
    return None


def verify_commit_on_github(repo: str, sha: str, root: Path) -> bool:
    try:
        data = gh_api(f"repos/{repo}/commits/{sha}", root=root)
        return data.get("sha") == sha
    except RuntimeError:
        return False


def ensure_tools_for_checks(checks: Sequence[CheckSpec]) -> None:
    missing: list[str] = []
    for check in checks:
        for cmd in check.commands:
            exe = cmd[0]
            if not os.path.isabs(exe) and shutil.which(exe) is None and exe not in missing:
                missing.append(exe)
    if missing:
        raise SystemExit(f"signoff: missing required tool(s) in PATH: {', '.join(missing)}")


def run_checks(
    root: Path,
    checks: Sequence[CheckSpec],
    *,
    fail_fast: bool = False,
) -> tuple[list[CheckResult], float]:
    ensure_tools_for_checks(checks)
    results: list[CheckResult] = []
    suite_start = time.monotonic()
    for index, check in enumerate(checks, 1):
        print(f"\n==> [{index}/{len(checks)}] {check.title} ({check.name})", flush=True)
        step_start = time.monotonic()
        passed = True
        failed_cmd: tuple[str, ...] | None = None
        exit_code = 0
        for cmd in check.commands:
            print("  $", " ".join(cmd), flush=True)
            proc = subprocess.run(cmd, cwd=root)
            if proc.returncode != 0:
                passed = False
                failed_cmd = cmd
                exit_code = proc.returncode
                break
        elapsed = time.monotonic() - step_start
        results.append(
            CheckResult(
                name=check.name,
                title=check.title,
                passed=passed,
                elapsed_seconds=elapsed,
                failed_command=failed_cmd,
                exit_code=exit_code,
            )
        )
        status_label = "PASS" if passed else f"FAIL (exit {exit_code})"
        print(f"<== {check.name}: {status_label} ({elapsed:.1f}s)", flush=True)
        if not passed and fail_fast:
            break
    return results, time.monotonic() - suite_start


def format_summary(results: Sequence[CheckResult], total_seconds: float) -> str:
    lines = ["", "Local CI summary:"]
    for r in results:
        mark = "PASS" if r.passed else "FAIL"
        line = f"  [{mark}] {r.name:<10} {r.title:<26} {r.elapsed_seconds:5.1f}s"
        if r.failed_command:
            line += f"  ({' '.join(r.failed_command)})"
        lines.append(line)
    passed_count = sum(1 for r in results if r.passed)
    lines.append(f"Total: {passed_count}/{len(results)} passed in {total_seconds:.1f}s")
    return "\n".join(lines)


def cmd_run(args: argparse.Namespace, root: Path) -> int:
    all_checks = build_checks(strict_sources=args.strict_sources)
    try:
        checks = select_checks(all_checks, args.only)
    except ValueError as exc:
        print(f"signoff: {exc}", file=sys.stderr)
        return 2
    results, total = run_checks(root, checks, fail_fast=args.fail_fast)
    print(format_summary(results, total), flush=True)
    return 0 if all(r.passed for r in results) else 1


def cmd_sign(args: argparse.Namespace, root: Path) -> int:
    dirty = working_tree_dirty(root)
    if dirty:
        print("signoff: working tree is not clean. Commit or stash changes before signing off:", file=sys.stderr)
        print(dirty, file=sys.stderr)
        print("Tip: use `zsh scripts/signoff.sh run` to run checks without publishing a signoff.", file=sys.stderr)
        return 1

    head_before = git_read(root, "rev-parse", "HEAD")
    branch = current_branch(root)
    repo = detect_github_repo(root, args.repo)

    if args.push:
        if not branch:
            print("signoff: cannot use --push on detached HEAD.", file=sys.stderr)
            return 1
        if branch in PROTECTED_BRANCHES:
            print(
                f"signoff: refusing --push directly to protected branch `{branch}`. "
                "Push from a feature or release branch and merge via PR.",
                file=sys.stderr,
            )
            return 1

    if not args.dry_run and not args.push:
        if not verify_commit_on_github(repo, head_before, root):
            hint = f"git push -u origin {branch}" if branch else "git push"
            print(
                f"signoff: commit {head_before[:10]} is not on GitHub ({repo}) yet.\n"
                f"Push first (`{hint}`) or re-run with `--push`.",
                file=sys.stderr,
            )
            return 1

    checks = build_checks(strict_sources=args.strict_sources)
    results, total = run_checks(root, checks, fail_fast=args.fail_fast)
    print(format_summary(results, total), flush=True)
    if not all(r.passed for r in results):
        print("\nsignoff: checks failed; no GitHub status was posted.", file=sys.stderr)
        return 1

    head_after = git_read(root, "rev-parse", "HEAD")
    dirty_after = working_tree_dirty(root)
    if head_after != head_before or dirty_after:
        print(
            "signoff: repository state changed while checks were running; refusing to publish signoff.",
            file=sys.stderr,
        )
        return 1

    actor = detect_actor(root)
    description = build_success_description(actor, results, total)
    payload = build_status_payload(
        state="success",
        context=args.context,
        description=description,
        target_url=default_target_url(root, args.url),
    )

    if args.dry_run:
        print(f"\n[dry-run] Would POST repos/{repo}/statuses/{head_after}:", flush=True)
        print(json.dumps(payload, indent=2), flush=True)
        return 0

    if args.push:
        print(f"\n==> Pushing {branch} to origin...", flush=True)
        proc = subprocess.run(["git", "-C", str(root), "push", "-u", "origin", branch])
        if proc.returncode != 0:
            print("signoff: git push failed; status not posted.", file=sys.stderr)
            return proc.returncode
        if not verify_commit_on_github(repo, head_after, root):
            print(f"signoff: commit {head_after[:10]} still not visible on {repo}.", file=sys.stderr)
            return 1

    try:
        response = gh_api(f"repos/{repo}/statuses/{head_after}", method="POST", payload=payload, root=root)
    except RuntimeError as exc:
        print(f"signoff: {exc}", file=sys.stderr)
        return 1

    print(
        f"\nSigned off {repo}@{head_after[:10]} "
        f"[{response.get('context', args.context)}={response.get('state', 'success')}]: "
        f"{response.get('description', description)}",
        flush=True,
    )
    return 0


def cmd_status(args: argparse.Namespace, root: Path) -> int:
    sha = git_read(root, "rev-parse", "--verify", f"{args.ref}^{{commit}}")
    repo = detect_github_repo(root, args.repo)
    try:
        combined = gh_api(f"repos/{repo}/commits/{sha}/status", root=root)
    except RuntimeError as exc:
        print(f"signoff: {exc}", file=sys.stderr)
        return 1
    summary = summarize_commit_statuses(combined, context=args.context)
    mark = "OK" if summary["signed_off"] else "NOT SIGNED OFF"
    print(f"Commit:  {repo}@{sha[:10]}")
    print(f"Context: {summary['context']} -> {summary['signoff_state']} ({mark})")
    if summary["description"]:
        print(f"Details: {summary['description']}")
    if summary["creator"]:
        print(f"Actor:   @{summary['creator']} ({summary['updated_at']})")
    if summary["other_statuses"]:
        print("Other statuses:")
        for other in summary["other_statuses"]:
            print(f"  - {other['context']}: {other['state']} ({other['description']})")
    return 0 if summary["signed_off"] else 1


def cmd_fail(args: argparse.Namespace, root: Path) -> int:
    sha = git_read(root, "rev-parse", "--verify", f"{args.commit}^{{commit}}")
    repo = detect_github_repo(root, args.repo)
    actor = detect_actor(root)
    reason = " ".join(args.reason).strip() or "signoff revoked / local check failed"
    payload = build_status_payload(
        state="failure",
        context=args.context,
        description=build_failure_description(actor, reason),
        target_url=default_target_url(root, args.url),
    )
    if args.dry_run:
        print(f"[dry-run] Would POST repos/{repo}/statuses/{sha}:", flush=True)
        print(json.dumps(payload, indent=2), flush=True)
        return 0
    try:
        response = gh_api(f"repos/{repo}/statuses/{sha}", method="POST", payload=payload, root=root)
    except RuntimeError as exc:
        print(f"signoff: {exc}", file=sys.stderr)
        return 1
    print(
        f"Marked {repo}@{sha[:10]} [{response.get('context', args.context)}={response.get('state', 'failure')}]: "
        f"{response.get('description', payload['description'])}",
        flush=True,
    )
    return 0


def _describe_app_id(app_id: int | None) -> str:
    if app_id == GITHUB_ACTIONS_APP_ID:
        return "GitHub Actions"
    if app_id in (None, -1):
        return "any source (Commit Status / signoff)"
    return f"app_id={app_id}"


def cmd_protection(args: argparse.Namespace, root: Path) -> int:
    repo = detect_github_repo(root, args.repo)
    branch = args.branch
    try:
        current = gh_api(f"repos/{repo}/branches/{branch}/protection/required_status_checks", root=root)
    except RuntimeError as exc:
        print(f"signoff: could not read branch protection for {repo}:{branch}: {exc}", file=sys.stderr)
        return 1

    current_checks = current.get("checks") or [
        {"context": ctx, "app_id": None} for ctx in (current.get("contexts") or [])
    ]
    strict = bool(current.get("strict", True))

    print(f"Branch protection for {repo}:{branch} (strict={strict}):")
    if not current_checks:
        print("  (no required status checks)")
    for check in current_checks:
        print(f"  - {check.get('context')} [{_describe_app_id(check.get('app_id'))}]")

    if args.protection_action == "show":
        has_signoff = any(
            c.get("context") == args.context and c.get("app_id") in (None, -1)
            for c in current_checks
        )
        has_actions = any(c.get("app_id") == GITHUB_ACTIONS_APP_ID for c in current_checks)
        if has_signoff and not has_actions:
            print(f"\nStatus: configured for local `{args.context}` (no GitHub Actions dependency).")
        else:
            print(
                f"\nStatus: not yet migrated to `{args.context}` only. "
                f"Preview with: zsh scripts/signoff.sh protection apply --branch {branch}"
            )
        return 0

    payload = build_protection_payload(context=args.context, strict=strict)
    print(f"\nPlanned PATCH repos/{repo}/branches/{branch}/protection/required_status_checks:")
    print(json.dumps(payload, indent=2))
    print("(Preserves required PR reviews, conversation resolution, and all other branch rules.)")

    if not args.yes:
        print(
            f"\nDry-run only. Re-run with `--yes` to apply:\n"
            f"  zsh scripts/signoff.sh protection apply --branch {branch} --yes"
        )
        return 0

    try:
        updated = gh_api(
            f"repos/{repo}/branches/{branch}/protection/required_status_checks",
            method="PATCH",
            payload=payload,
            root=root,
        )
    except RuntimeError as exc:
        print(f"signoff: {exc}", file=sys.stderr)
        return 1

    print("\nUpdated required status checks:")
    for check in updated.get("checks") or []:
        print(f"  - {check.get('context')} [{_describe_app_id(check.get('app_id'))}]")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="scripts/signoff.sh",
        description="Run BlackWine local CI checks and publish a GitHub `signoff` commit status.",
    )
    sub = parser.add_subparsers(dest="command")

    p_sign = sub.add_parser("sign", help="Run all checks on a clean tree and post the GitHub `signoff` status (default).")
    p_sign.add_argument("--push", action="store_true", help="Push current non-main branch after checks pass, then sign off.")
    p_sign.add_argument("--strict-sources", action="store_true", help="Also verify pinned external BW_HOME/src repos and runtime.")
    p_sign.add_argument("--fail-fast", action="store_true", help="Stop immediately on the first failing check.")
    p_sign.add_argument("--dry-run", action="store_true", help="Run all checks and print status payload without posting to GitHub.")
    p_sign.add_argument("--context", default=DEFAULT_CONTEXT, help=f"Commit status context (default: {DEFAULT_CONTEXT}).")
    p_sign.add_argument("--url", help="Optional target_url attached to the commit status.")
    p_sign.add_argument("--repo", help="GitHub repository in owner/repo format (auto-detected from origin).")

    p_run = sub.add_parser("run", help="Run checks locally without contacting GitHub (allows dirty working tree).")
    p_run.add_argument(
        "--only",
        action="append",
        help="Comma-separated subset of checks: cleanroom,docs,scripts,telemetry,swift.",
    )
    p_run.add_argument("--strict-sources", action="store_true", help="Also verify pinned external BW_HOME/src repos and runtime.")
    p_run.add_argument("--fail-fast", action="store_true", help="Stop immediately on the first failing check.")

    p_status = sub.add_parser("status", help="Inspect GitHub signoff status for a commit.")
    p_status.add_argument("ref", nargs="?", default="HEAD", help="Git ref or SHA to inspect (default: HEAD).")
    p_status.add_argument("--context", default=DEFAULT_CONTEXT, help=f"Commit status context (default: {DEFAULT_CONTEXT}).")
    p_status.add_argument("--repo", help="GitHub repository in owner/repo format.")

    p_fail = sub.add_parser("fail", help="Post a failure status for the signoff context (revoke signoff).")
    p_fail.add_argument("reason", nargs="*", help="Reason shown on the GitHub commit status.")
    p_fail.add_argument("--commit", default="HEAD", help="Git ref or SHA to mark failed (default: HEAD).")
    p_fail.add_argument("--context", default=DEFAULT_CONTEXT, help=f"Commit status context (default: {DEFAULT_CONTEXT}).")
    p_fail.add_argument("--url", help="Optional target_url attached to the commit status.")
    p_fail.add_argument("--repo", help="GitHub repository in owner/repo format.")
    p_fail.add_argument("--dry-run", action="store_true", help="Print payload without posting to GitHub.")

    p_prot = sub.add_parser("protection", help="Inspect or switch branch protection required checks to `signoff`.")
    prot_sub = p_prot.add_subparsers(dest="protection_action", required=True)

    p_prot_show = prot_sub.add_parser("show", help="Show current required status checks on a branch.")
    p_prot_show.add_argument("--branch", default="main", help="Branch name (default: main).")
    p_prot_show.add_argument("--context", default=DEFAULT_CONTEXT, help=f"Signoff context name (default: {DEFAULT_CONTEXT}).")
    p_prot_show.add_argument("--repo", help="GitHub repository in owner/repo format.")

    p_prot_apply = prot_sub.add_parser("apply", help="Replace required status checks with `signoff` (dry-run without --yes).")
    p_prot_apply.add_argument("--branch", default="main", help="Branch name (default: main).")
    p_prot_apply.add_argument("--context", default=DEFAULT_CONTEXT, help=f"Signoff context name (default: {DEFAULT_CONTEXT}).")
    p_prot_apply.add_argument("--repo", help="GitHub repository in owner/repo format.")
    p_prot_apply.add_argument("--yes", action="store_true", help="Apply the branch protection update on GitHub.")

    return parser


def normalize_argv(argv: Sequence[str]) -> list[str]:
    args = list(argv)
    if not args:
        return ["sign"]
    if args[0] in ("-h", "--help") or args[0] in KNOWN_SUBCOMMANDS:
        return args
    if args[0].startswith("-"):
        return ["sign", *args]
    return args


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    args = parser.parse_args(normalize_argv(raw_argv))
    root = repo_root()

    if args.command == "run":
        return cmd_run(args, root)
    if args.command == "sign":
        return cmd_sign(args, root)
    if args.command == "status":
        return cmd_status(args, root)
    if args.command == "fail":
        return cmd_fail(args, root)
    if args.command == "protection":
        return cmd_protection(args, root)
    parser.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
