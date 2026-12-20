import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("publish_beta", Path(__file__).with_name("publish-beta.py"))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


class BetaTests(unittest.TestCase):
    def test_next_beta(self):
        self.assertEqual(release.next_beta("v0.1.0-beta.9"), "0.1.0-beta.10")
        for wrong in ["v0.1.0", "v0.1.0-rc.1", "v0.1.0-beta.5-dev"]:
            with self.assertRaises(SystemExit):
                release.next_beta(wrong)

    def test_rejects_incomplete_or_changed_upload(self):
        with tempfile.TemporaryDirectory() as tmp:
            asset = Path(tmp) / "latest.json"
            asset.write_bytes(b"{}")
            metadata = dict(state="uploaded", digest="sha256:" + release.digest(asset), name=asset.name, size=2)
            release.check_assets([metadata], [asset])
            for invalid in ([], [metadata, metadata], [dict(metadata, state="starter")],
                            [dict(metadata, size=3)], [dict(metadata, digest="sha256:bad")]):
                with self.assertRaises(SystemExit):
                    release.check_assets(invalid, [asset])


if __name__ == "__main__":
    unittest.main()
