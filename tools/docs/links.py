#!/usr/bin/env python3
"""Deterministic docs check: broken links/paths, orphan docs and the folder map.

Usage: tools/docs/links.py [--ref REV] [--orphans | --map | --new-since BASE] [--history] [--exclude PREFIX ...]
  Default: lists markdown links [x](path) and `backtick` paths pointing to repo files
  (docs/, tools/, app/, scripts/, assets/, tests/, .claude/) that do not exist in
  git ls-files or on disk.
  Lines containing "historial de git" are accepted (intentional reference to a deleted doc).
  --history: separates HISTORY (path existed in git: `git log --all -- path`) from BROKEN.
  --orphans: lists tracked .md files not referenced by any other tracked file.
  --map: compares the tracked folders of level 1 and 2 against the folder paths in
         backticks of "## Estructura" in tools/README.md (CLAUDE.md in older revisions):
           UNDOCUMENTED <dir>  tracked folder of level 1 or 2 missing from that section:
                               every one must be listed (a level-1 folder is covered by
                               a listed child; a listed parent does NOT cover an unlisted
                               level-2 folder; folders marked ignored are not exempt)
           STALE <dir>         listed folder that is not tracked (lines saying the
                               folder is ignored, like scratch/ or build/, are exempt from STALE only)
  --ref REV: inspect the tree of a git revision (branch, sha) instead of the working
         tree, without checking it out. Existence is then decided by that tree only.
  --new-since BASE: with or without --ref, prints only findings in .md files changed
         between BASE and the inspected tree that BASE did not already have (same file,
         kind and target). Implies --history: paths that exist in git history
         (HISTORY) are accepted; only new BROKEN entries are findings (NEW-BROKEN).
Exits 0 if no findings, 1 if any, 2 on invalid usage. Read-only; modifies nothing.
"""
import os, re, subprocess, sys

PATH_PREFIXES = ("docs/", "tools/", "app/", "scripts/", "assets/", "tests/", ".claude/", ".github/")
MARKDOWN_LINK = re.compile(r"\]\(([^)\s#]+)(?:#[^)]*)?\)")
BACKTICK_PATH = re.compile(r"`([A-Za-z0-9_./\-]+)`")
BACKTICK_DIR = re.compile(r"`([A-Za-z0-9_.\-][A-Za-z0-9_./\-]*/)`")
IGNORED_MARK = re.compile(r"(?i)\bignorad[oa]s?\b|\bignored\b")


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout


class Tree:
    """Tracked files of the working tree (ref=None) or of a git revision."""

    def __init__(self, ref=None):
        self.ref = ref
        listing = git("ls-tree", "-r", "--name-only", ref) if ref else git("ls-files")
        self.files = [line for line in listing.splitlines() if line]
        self.file_set = set(self.files)
        self.dirs = set()
        for path in self.files:
            directory = os.path.dirname(path)
            while directory and directory not in self.dirs:
                self.dirs.add(directory); directory = os.path.dirname(directory)
        self._cache = {}

    def exists(self, path):
        path = os.path.normpath(path).rstrip("/")
        if path in self.file_set or path in self.dirs:
            return True
        return self.ref is None and os.path.exists(path)

    def read_many(self, paths):
        """Returns {path: text}; one git cat-file process for a revision."""
        missing = [path for path in paths if path not in self._cache]
        if self.ref is None:
            for path in missing:
                try:
                    with open(path, encoding="utf-8", errors="ignore") as handle: self._cache[path] = handle.read()
                except (IsADirectoryError, FileNotFoundError): self._cache[path] = ""
        elif missing:
            request = "".join(f"{self.ref}:{path}\n" for path in missing).encode()
            output = subprocess.run(["git", "cat-file", "--batch"], input=request, capture_output=True, check=True).stdout
            offset = 0
            for path in missing:
                header_end = output.index(b"\n", offset)
                header = output[offset:header_end].split()
                if len(header) < 3 or header[1] == b"missing":
                    self._cache[path] = ""; offset = header_end + 1; continue
                size = int(header[2])
                self._cache[path] = output[header_end + 1:header_end + 1 + size].decode("utf-8", errors="ignore")
                offset = header_end + 1 + size + 1
        return {path: self._cache[path] for path in paths}


def find_broken(tree, markdown_files, check_history):
    """Yields (tag, markdown_path, line_number, kind, target)."""
    history_cache = {}
    def last_commit_in_history(path):
        if path not in history_cache:
            result = subprocess.run(["git", "log", "--all", "--format=%h", "-1", "--", path], capture_output=True, text=True)
            history_cache[path] = result.stdout.strip()
        return history_cache[path]
    for markdown_path, text in tree.read_many(markdown_files).items():
        for line_number, line in enumerate(text.splitlines(), 1):
            if "historial de git" in line or "git history" in line: continue
            for pattern, kind in ((MARKDOWN_LINK, "link"), (BACKTICK_PATH, "path")):
                for target in pattern.findall(line):
                    if target.startswith(("http", "mailto:")): continue
                    if kind == "path" and not target.startswith(PATH_PREFIXES): continue
                    if any(char in target for char in "<>*{}$") or "NNNN" in target: continue
                    candidate = os.path.normpath(os.path.join(os.path.dirname(markdown_path), target)) if kind == "link" else target
                    if not tree.exists(candidate) and not tree.exists(target):
                        commit = last_commit_in_history(target) if check_history else ""
                        yield (f"HISTORY({commit})" if commit else "BROKEN", markdown_path, line_number, kind, target)


def structure_section(text):
    lines, inside = [], False
    for line in text.splitlines():
        if line.startswith("## "):
            inside = line.strip() == "## Estructura"; continue
        if inside: lines.append(line)
    return lines


def check_map(tree):
    """Prints UNDOCUMENTED/STALE findings; returns their count."""
    source = "CLAUDE.md" if "CLAUDE.md" in tree.file_set else "tools/README.md"
    if source not in tree.file_set:
        print(f"MAP-ERROR {source} not tracked"); return 1
    listed, ignored = set(), set()
    for line in structure_section(tree.read_many([source])[source]):
        for target in BACKTICK_DIR.findall(line):
            if target.startswith(("~", "/", ".")) and not target.startswith((".claude/", ".github/")): continue
            (ignored if IGNORED_MARK.search(line) else listed).add(target.rstrip("/"))
    if not listed:
        print(f"MAP-ERROR no folder paths in the '## Estructura' section of {source}"); return 1
    real = {directory for directory in tree.dirs if directory.count("/") <= 1}
    findings = 0
    for directory in sorted(real):
        if "/" not in directory:
            covered = directory in listed or any(entry.startswith(directory + "/") for entry in listed)
        else:
            covered = directory in listed
        if not covered:
            print(f"UNDOCUMENTED {directory}/"); findings += 1
    for entry in sorted(listed):
        if entry not in tree.dirs:
            print(f"STALE {entry}/"); findings += 1
    return findings


def main():
    args = sys.argv[1:]
    if "--help" in args or "-h" in args:
        print(__doc__); return 0
    def take_value(flag):
        if flag not in args: return None
        index = args.index(flag)
        if index + 1 >= len(args):
            print(f"links.py: {flag} requires a value", file=sys.stderr); sys.exit(2)
        value = args[index + 1]; del args[index:index + 2]; return value
    ref = take_value("--ref")
    base = take_value("--new-since")
    excluded_prefixes = []
    if "--exclude" in args:
        index = args.index("--exclude"); excluded_prefixes = args[index + 1:]
    for rev in (ref, base):
        if rev and subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}"], capture_output=True).returncode:
            print(f"links.py: unknown revision {rev}", file=sys.stderr); return 2
    tree = Tree(ref)
    if "--map" in args:
        return 1 if check_map(tree) else 0
    markdown_files = [path for path in tree.files if path.endswith(".md") and not any(path.startswith(prefix) for prefix in excluded_prefixes)]
    if "--orphans" in args:
        texts = tree.read_many([path for path in tree.files if not path.startswith("docs/api/")])
        finding_count = 0
        for markdown_path in markdown_files:
            base_name = os.path.basename(markdown_path); stem = base_name[:-3]
            referrers = [path for path, text in texts.items() if path != markdown_path and (markdown_path in text or base_name in text or stem in text)]
            if not referrers:
                print(f"ORPHAN {markdown_path}"); finding_count += 1
        return 1 if finding_count else 0
    finding_count = 0
    if base:
        diff_args = ["diff", "--name-only", "--no-renames", base] + ([ref] if ref else [])
        changed = set(git(*diff_args).splitlines())
        if not ref:
            changed |= set(git("ls-files", "--others", "--exclude-standard").splitlines())
        # Paths deleted by the branch stay in git history, so (as with --history) they
        # are HISTORY, not BROKEN: only changed docs can add new BROKEN entries.
        scope = [path for path in markdown_files if path in changed]
        base_tree = Tree(base)
        base_scope = [path for path in scope if path in base_tree.file_set]
        known = {(path, kind, target) for _, path, _, kind, target in find_broken(base_tree, base_scope, False)}
        for tag, path, line_number, kind, target in find_broken(tree, scope, True):
            if (path, kind, target) in known or tag != "BROKEN": continue
            print(f"NEW-BROKEN {path}:{line_number} {kind} {target}"); finding_count += 1
        return 1 if finding_count else 0
    for tag, path, line_number, kind, target in find_broken(tree, markdown_files, "--history" in args):
        print(f"{tag} {path}:{line_number} {kind} {target}"); finding_count += 1
    return 1 if finding_count else 0


if __name__ == "__main__":
    sys.exit(main())
