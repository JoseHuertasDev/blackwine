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

    def test_parse_source_pins_ignores_toolchain_tags(self):
        lock = (
            'WINE_FORK_HTTPS="https://example.com/wine.git"\n'
            'WINE_TAG="wine-beta.15"\n'
            'FEX_FORK_HTTPS="https://example.com/wine.git"\n'
            'FEX_TAG="fex-beta.15"\n'
            'MULLION_FORK_HTTPS="https://example.com/mullion.git"\n'
            'MULLION_TAG="mullion-beta.14"\n'
            'ALLOY_FORK_HTTPS="https://example.com/alloy.git"\n'
            'ALLOY_TAG="alloy-beta.14"\n'
            'LLVM15_TAG="llvmorg-15.0.7"\n'
        )
        pins = release.parse_source_pins(lock)
        self.assertEqual(set(pins.keys()), {"wine", "fex", "mullion", "alloy"})
        self.assertEqual(pins["wine"], ("https://example.com/wine.git", "wine-beta.15"))

    def test_peel_ls_remote_tag_prefers_annotated_commit(self):
        tag_obj = "1" * 40
        commit = "a" * 40
        out = f"{tag_obj}\trefs/tags/wine-beta.15\n{commit}\trefs/tags/wine-beta.15^{{}}\n"
        self.assertEqual(release.peel_ls_remote_tag(out, "wine-beta.15"), commit)
        light = f"{commit}\trefs/tags/wine-beta.15\n"
        self.assertEqual(release.peel_ls_remote_tag(light, "wine-beta.15"), commit)
        with self.assertRaises(SystemExit):
            release.peel_ls_remote_tag("", "wine-beta.15")


if __name__ == "__main__":
    unittest.main()
