#!/usr/bin/env python3
"""Tests for tools/docs/links.py (--map, --ref, --new-since) on temporary git repos.
Usage: python3 tools/docs/test_links.py"""
import pathlib, shutil, subprocess, sys, tempfile, unittest

HERE = pathlib.Path(__file__).resolve().parent
LINKS = HERE / "links.py"

CLAUDE_MD = """# x

## Estructura

- `agents/`: roles
- `tools/`: scripts
- `docs/specs/`: specs
- `tools/docs/`: docs checks
- `tools/coord/`: coordinator scripts
- `docs/qa/`: QA reports
- `scratch/`: prototypes (ignorado por git)

## Convenciones
"""


def git(cwd, *args):
    return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True, check=True).stdout.strip()


class Repo:
    def __init__(self):
        self.path = pathlib.Path(tempfile.mkdtemp())
        git(self.path, "init", "-q", "-b", "main")
        git(self.path, "config", "user.email", "t@example.invalid"); git(self.path, "config", "user.name", "t")
        self.write("CLAUDE.md", CLAUDE_MD)
        self.write("agents/coordinator.md", "see `docs/specs/0001-a.md`\n")
        self.write("docs/specs/0001-a.md", "spec\n")
        self.write("docs/qa/README", "reports\n"); self.write("tools/coord/README", "scripts\n")
        (self.path / "tools/docs").mkdir(parents=True)
        shutil.copy(LINKS, self.path / "tools/docs/links.py")
        self.commit("base")

    def write(self, rel, text):
        target = self.path / rel; target.parent.mkdir(parents=True, exist_ok=True); target.write_text(text)

    def commit(self, message):
        git(self.path, "add", "-A"); git(self.path, "commit", "-qm", message)

    def links(self, *args):
        return subprocess.run([sys.executable, "-I", str(LINKS), *args], cwd=self.path, capture_output=True, text=True)

    def cleanup(self):
        shutil.rmtree(self.path, ignore_errors=True)


class LinksTest(unittest.TestCase):
    def setUp(self):
        self.repo = Repo()

    def tearDown(self):
        self.repo.cleanup()

    def test_map_ok(self):
        result = self.repo.links("--map")
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_map_in_tools_readme_and_earlier_revision(self):
        git(self.repo.path, "mv", "CLAUDE.md", "tools/README.md")
        self.repo.commit("move folder map")
        for ref in ("HEAD", "HEAD~1"):
            result = self.repo.links("--map", "--ref", ref)
            self.assertEqual(result.returncode, 0, result.stdout)
        self.repo.write("tools/README.md", "# No map\n")
        self.assertEqual(self.repo.links("--map").returncode, 1)

    def test_map_undocumented_folder(self):
        self.repo.write("docs/nuevo/a.md", "x\n"); self.repo.commit("new folder")
        result = self.repo.links("--map")
        self.assertEqual(result.returncode, 1); self.assertIn("UNDOCUMENTED docs/nuevo/", result.stdout)

    def test_map_level_three_is_ignored(self):
        self.repo.write("docs/specs/deep/a.md", "x\n"); self.repo.commit("deep")
        self.assertEqual(self.repo.links("--map").returncode, 0)

    def test_map_stale_folder(self):
        git(self.repo.path, "rm", "-rq", "docs/specs"); self.repo.commit("drop specs")
        result = self.repo.links("--map")
        self.assertEqual(result.returncode, 1); self.assertIn("STALE docs/specs/", result.stdout)

    def test_map_ref_without_checkout(self):
        git(self.repo.path, "checkout", "-qb", "side")
        self.repo.write("tools/nuevo/a.sh", "x\n"); self.repo.commit("side")
        git(self.repo.path, "checkout", "-q", "main")
        self.assertEqual(self.repo.links("--map").returncode, 0)
        result = self.repo.links("--map", "--ref", "side")
        self.assertEqual(result.returncode, 1); self.assertIn("UNDOCUMENTED tools/nuevo/", result.stdout)

    def test_unknown_ref(self):
        self.assertEqual(self.repo.links("--map", "--ref", "nope").returncode, 2)

    def test_default_with_ref(self):
        git(self.repo.path, "checkout", "-qb", "side")
        self.repo.write("agents/qa.md", "see `docs/specs/9999-missing.md`\n"); self.repo.commit("bad cite")
        git(self.repo.path, "checkout", "-q", "main")
        self.assertEqual(self.repo.links().returncode, 0)
        result = self.repo.links("--ref", "side")
        self.assertEqual(result.returncode, 1); self.assertIn("BROKEN agents/qa.md:1 path docs/specs/9999-missing.md", result.stdout)

    def test_new_since_ignores_preexisting(self):
        self.repo.write("agents/old.md", "future `docs/specs/0002-future.md`\n"); self.repo.commit("preexisting future cite")
        git(self.repo.path, "checkout", "-qb", "side")
        self.repo.write("agents/old.md", "future `docs/specs/0002-future.md`\nmore text\n"); self.repo.commit("touch")
        self.assertEqual(self.repo.links("--ref", "side", "--new-since", "main").returncode, 0)

    def test_new_since_flags_new_broken(self):
        git(self.repo.path, "checkout", "-qb", "side")
        self.repo.write("agents/qa.md", "see `docs/specs/9999-missing.md`\n"); self.repo.commit("bad cite")
        result = self.repo.links("--ref", "side", "--new-since", "main")
        self.assertEqual(result.returncode, 1); self.assertIn("NEW-BROKEN agents/qa.md:1", result.stdout)

    def test_new_since_accepts_history(self):
        git(self.repo.path, "checkout", "-qb", "side")
        git(self.repo.path, "rm", "-q", "docs/specs/0001-a.md"); self.repo.write("docs/specs/keep.md", "x\n")
        self.repo.write("agents/qa.md", "was `docs/specs/0001-a.md`\n"); self.repo.commit("history cite")
        self.assertEqual(self.repo.links("--ref", "side", "--new-since", "main").returncode, 0)


class MapDepthTest(unittest.TestCase):
    def setUp(self):
        self.repo = Repo()

    def tearDown(self):
        self.repo.cleanup()

    def assert_undocumented(self, path, folder):
        self.repo.write(path, "x\n"); self.repo.commit("add")
        result = self.repo.links("--map")
        self.assertEqual(result.returncode, 1, result.stdout); self.assertIn(f"UNDOCUMENTED {folder}", result.stdout)

    def test_listed_parent_does_not_cover_level_two_tools(self):
        self.assert_undocumented("tools/nuevo/a.sh", "tools/nuevo/")

    def test_listed_parent_does_not_cover_level_two_agents(self):
        self.assert_undocumented("agents/nuevo/a.md", "agents/nuevo/")

    def test_tracked_file_in_ignored_folder(self):
        self.assert_undocumented("scratch/x.txt", "scratch/")


if __name__ == "__main__":
    unittest.main(verbosity=1)
