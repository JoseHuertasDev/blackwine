# Agent Instructions (BlackWine)

## Mandatory Local CI & Signoff (Every PR)

BlackWine does **not** run GitHub Actions automatically on pushes or pull requests (`.github/workflows/ci.yml` is manual-only `workflow_dispatch`). Verification runs locally on Apple Silicon and is reported to GitHub via the `signoff` commit status.

**Every agent opening or updating a pull request targeting `main` MUST:**

1. Work on a topic branch — **never push directly to `main`**.
2. Keep all changes committed (clean working tree) before signing off.
3. Run the full local verification suite and publish the `signoff` status on the exact latest commit:
   ```zsh
   zsh scripts/signoff.sh --push
   ```
   (Or `git push -u origin <branch>` followed by `zsh scripts/signoff.sh`.)
4. **Re-run `zsh scripts/signoff.sh --push` after every new commit** pushed to the PR. GitHub evaluates required checks against the latest `HEAD` SHA, so pushing an unsigned commit leaves the PR unverified.
5. Confirm the status is green on GitHub before handing off:
   ```zsh
   zsh scripts/signoff.sh status
   ```

### What `scripts/signoff.sh` verifies

Running `zsh scripts/signoff.sh` executes all five required suites locally (`tools/signoff/signoff.py`):

- `cleanroom`: `zsh tools/cleanroom/check.sh --repo-only` (clean-room IP boundaries, licenses, and `sources.lock` pins)
- `docs`: `python3 tools/docs/links.py --map`, `python3 tools/docs/links.py`, and `python3 tools/docs/test_links.py`
- `scripts`: `python3 scripts/test_publish_beta.py` and `python3 tools/signoff/test_signoff.py`
- `telemetry`: `node --test server/telemetry/worker.test.mjs`
- `swift`: `swift test --package-path app`

### Strict rules

- **Never fake a signoff:** never call GitHub's commit status API directly to post `signoff=success` without running `zsh scripts/signoff.sh`, and never sign off with uncommitted changes.
- **Iterating locally:** while developing on a dirty tree or running a subset of checks, use `zsh scripts/signoff.sh run` or `zsh scripts/signoff.sh run --only swift,docs` (never publishes to GitHub).
- **Releases:** before a release PR, run `zsh scripts/signoff.sh --strict-sources --push` so `tools/cleanroom/check.sh --strict-sources` also validates the pinned external forks in `BW_HOME/src` and runtime portability.
- **Repository rules:** never bypass branch protection or change GitHub repository rules without explicit maintainer approval.
- **Documentation & folder map:** if you add or remove a level-1 or level-2 tracked directory, update `## Estructura` in [tools/README.md](tools/README.md) so `tools/docs/links.py --map` passes.
