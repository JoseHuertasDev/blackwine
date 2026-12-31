#!/bin/zsh
# signoff.sh — run BlackWine local CI checks and post a GitHub `signoff` commit status.
# Usage:
#   zsh scripts/signoff.sh [sign] [--push] [--strict-sources] [--dry-run]
#   zsh scripts/signoff.sh run [--only cleanroom,docs,scripts,telemetry,swift]
#   zsh scripts/signoff.sh status [REF]
#   zsh scripts/signoff.sh fail [REASON]
#   zsh scripts/signoff.sh protection show|apply [--yes]
set -euo pipefail

REPO_ROOT="${${(%):-%x}:A:h:h}"
exec python3 "$REPO_ROOT/tools/signoff/signoff.py" "$@"
