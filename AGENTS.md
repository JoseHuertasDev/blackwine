# BlackWine release workflow

## Where to open a PR

Read the middle column as the source for imports. The last column is both
the starting point for your topic branch and the destination of your PR.

| Component | Read upstream changes from | Start work here and target the PR here |
| --- | --- | --- |
| App, CLI, packaging | — | `JoseHuertasDev/blackwine:main` |
| Wine | `metalsharp/MetalSharp-Wine:source/wine` | `JoseHuertasDev/MetalSharp-Wine:blackwine/wine` |
| FEX | `metalsharp/MetalSharp-Wine:source/fex` | `JoseHuertasDev/MetalSharp-Wine:blackwine/fex` |
| Mullion | `dttdrv/mullion:main` | `JoseHuertasDev/mullion:main` |
| Alloy | `FlakeIdea/alloy:main` | `JoseHuertasDev/alloy:blackwine` |

- Set `origin` to the JoseHuertasDev repository and `upstream` to the original.
  Fetch `origin`, branch from the target above, and push only your topic branch.
  Check the base owner and branch in GitHub. Leave merging to the maintainer.
- For MetalSharp releases, read the `src/wine` and `src/FEX` submodule SHAs
  at the requested release. The fork’s `source/*` copies can lag upstream.
  Keep Wine and FEX changes separate, even though they share a repository.
- Mullion’s fork uses `main` directly. Ignore the older `blackwine` and
  `merge/upstream-main` branches when starting new work.
- Alloy uses two PRs for frame generation. Contributors target `blackwine`,
  then the maintainer promotes tested changes to the fork’s `main` (PRs #1 and #2).
- For imports, merge the selected upstream revision into a fresh topic branch
  based on the fork target. Record the SHA and preserve fork-specific changes.
  Send any contribution back to the original project in a separate PR.
- Merging a fork PR does not change the shipped runtime. After testing, tag
  the public revision and update the corresponding tag in `sources.lock`
  through a separate BlackWine PR. Never retarget an existing release tag.

## Testing upstream integrations

When the user asks to integrate changes from the original MetalSharp-Wine,
Mullion, or Alloy repository, first sync the local checkout with the
corresponding branch of our fork. Then integrate the requested upstream
changes and build a test version of BlackWine. The user will run a few
games to check for regressions.

## Protect main

- Never push directly to `JoseHuertasDev/blackwine:main`, including for releases.
  GitHub can accept an administrator push and report bypassed checks *after*
  the branch has changed. A successful push does not prove that CI passed.
- Start a release branch from current `origin/main`. Pin the tested Mullion
  revision in `sources.lock` and add `docs/estado/v<VERSION>.md`. Make sure
  the pinned commit is available in the public fork. Keep any upstream
  Mullion contribution separate from the BlackWine release PR.
- Push only the release branch. Show the PR title, body and target and get
  approval before opening it. Check current branch protection. At the time
  of writing, main requires one approving review and three successful checks
  on the latest PR commit, `Cleanroom & Docs`, `Telemetry Worker Tests` and
  `Swift Build & Tests`. Pending, skipped and local results do not count.
- If GitHub cancels the macOS job (`Swift Build & Tests`), read the check
  annotations. When no hosted runner picked it up and no steps ran (`steps: 0`,
  e.g. due to GitHub Actions macOS quota or runner capacity), retry the
  affected job on the same commit. If the hosted macOS runner still cannot be
  acquired after retrying, the repository owner may explicitly waive the hosted
  `Swift Build & Tests` check for that commit provided `Cleanroom & Docs` and
  `Telemetry Worker Tests` passed on GitHub and `swift test --package-path app`
  passed locally on the exact merged commit during the release build. If the
  runner actually executed tests and failed, never waive it — investigate the
  failure before retrying.
- A PR author cannot approve their own PR. If no eligible reviewer is
  available, report the blocker. Do not bypass protection or change the
  repository rules. Merge through GitHub once authorized and eligible.

## Build and publish

1. Use a clean checkout with full history and tags. Keep other sessions'
   work and local experiments out of the build. After merge, fetch main
   and use the actual merged commit. Confirm its CI passed and the version,
   pins and release notes still match. The build number comes from the
   commit count and can change during merge.
2. Verify the next version against GitHub Latest and check for an existing
   tag or draft. Set `BW_HOME` to the intended build environment. Verify
   Wine, FEX, Mullion and Alloy match `sources.lock`, including submodules.
   Confirm the runtime's provenance before packaging. A clean source tree
   alone does not establish which Wine and FEX binaries are installed.
3. Check the Developer ID identity, the loader provisioning profile
   (`BLACKWINE_LOADER_PROFILE`) and the Keychain notary profile
   (`BLACKWINE_NOTARY_PROFILE`). See `scripts/publish-beta.py` for defaults.
   Keep signing materials outside the repository and out of logs.
4. Run `python3 scripts/publish-beta.py "$VERSION"` with the version without
   the leading v. Use `--build` for local packaging and notarization only.
   The preflight checks do not enforce GitHub reviews or CI.
5. With explicit publication approval, verify the checkout is clean,
   `HEAD` matches the approved merged commit on remote main, and all
   required checks passed (or, for an unacquired `Swift Build & Tests` macOS
   runner with `steps: 0`, the owner explicitly waived that check and local
   `swift test --package-path app` passed on the same commit). Run
   `python3 scripts/publish-beta.py "$VERSION" --publish`.
   Verify the published tag, Latest, update manifest and four asset digests.
   If an upload fails, inspect the draft before retrying. Never overwrite
   a published tag.
