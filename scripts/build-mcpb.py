#!/usr/bin/env python3
"""Build a local Desktop Extension (.mcpb) archive for BlackWine.

Zero external dependencies. Produces a standard ZIP-based MCPB bundle whose
manifest points Claude Desktop to the local `blackwine-mcp` thin CLI proxy.
"""

import argparse
import json
import zipfile
from pathlib import Path


def build_manifest(version: str, mcp_command: str) -> dict:
    return {
        "manifest_version": "0.3",
        "name": "blackwine",
        "display_name": "BlackWine",
        "version": version,
        "description": (
            "Native ARM64 Windows compatibility layer for Apple Silicon "
            "(Wine 12+ ARM64/ARM64EC + FEX + Mullion/DXMT). Exposes factual "
            "architecture grounding, installed apps/prefixes/processes, "
            "persistent session history, shared agent memory, and dry-run/launch "
            "primitives via blackwinectl."
        ),
        "author": {
            "name": "BlackWine Contributors",
            "url": "https://github.com/JoseHuertasDev/blackwine",
        },
        "repository": {
            "type": "git",
            "url": "https://github.com/JoseHuertasDev/blackwine.git",
        },
        "license": "GPL-3.0-or-later",
        "compatibility": {
            "platforms": ["darwin"],
        },
        "server": {
            "type": "binary",
            "entry_point": mcp_command,
            "mcp_config": {
                "command": mcp_command,
                "args": [],
            },
        },
        "tools_generated": True,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Build BlackWine.mcpb archive.")
    parser.add_argument("--output", required=True, help="Output .mcpb path")
    parser.add_argument("--version", default="0.1.0", help="App/extension version")
    parser.add_argument(
        "--mcp-command",
        default="/Applications/BlackWine.app/Contents/MacOS/blackwine-mcp",
        help="Path to the local blackwine-mcp binary",
    )
    args = parser.parse_args()

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    manifest = build_manifest(version=args.version, mcp_command=args.mcp_command)
    manifest_bytes = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")

    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("manifest.json", manifest_bytes)

    print(f"Built {out_path}")


if __name__ == "__main__":
    main()
