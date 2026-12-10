"""최초 배포·재시도·기존 업데이트 보존·잘못된 산출물 차단 검사."""

import base64
import copy
import hashlib
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import release_feed as release


KEY = base64.b64encode(bytes(range(32))).decode()


class ReleaseFeedTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.feed = self.root / "appcast.xml"
        self.archive = self.root / "Taskbar.dmg"
        self.archive.write_bytes(b"verified package")
        self.metadata = {
            "version": "1.0.0", "build": 61, "minimumSystemVersion": "12.0",
            "archiveFormat": "dmg",
            "publicKey": KEY, "signature": base64.b64encode(bytes(range(64))).decode(),
            "length": self.archive.stat().st_size,
            "sha256": hashlib.sha256(self.archive.read_bytes()).hexdigest(),
        }

    def publish(self, data=None):
        release.publish(self.feed, data or self.metadata, self.archive, self.feed, KEY)

    def plan(self, version="1.0.0", releases=None):
        _, items = release.read_feed(self.feed)
        return release.plan(items, releases or [], f"v{version}", 60, KEY)

    def record(self, version="1.0.0", draft=False, prerelease=False):
        return {"tag_name": f"v{version}", "draft": draft, "prerelease": prerelease}

    def test_first_release_advances_project_build(self):
        self.assertEqual(self.plan(), {"version": "1.0.0", "build": 61, "reuse": False,
                                      "prerelease": False, "archiveFormat": "dmg"})

    def test_round_trip_and_retry_preserve_existing_entry(self):
        self.publish()
        before = self.feed.read_bytes()
        self.publish()
        self.assertEqual(self.feed.read_bytes(), before)
        self.assertEqual(release.read_feed(self.feed)[1], [self.metadata])
        self.assertTrue(self.plan(releases=[self.record()])["reuse"])

    def test_next_release_retains_previous_signature_and_hash(self):
        self.publish()
        new = {**self.metadata, "version": "1.1.0", "build": 62}
        self.assertEqual(self.plan("1.1.0", [self.record()])["build"], 62)
        self.publish(new)
        self.assertEqual(release.read_feed(self.feed)[1], [self.metadata, new])

    def test_next_beta_updates_feed_link_and_keeps_existing_release(self):
        first = {**self.metadata, "version": "1.0.0-beta.1", "build": 63}
        second = {**self.metadata, "version": "1.0.0-beta.2", "build": 64}
        self.publish(first)
        tree = ET.parse(self.feed)
        tree.find("channel/link").text = "https://chanhyung.kim/taskbar/appcast.xml"
        tree.write(self.feed)
        self.publish(second)
        root, items = release.read_feed(self.feed)
        self.assertEqual(root.findtext("channel/link"), release.FEED_URL)
        self.assertEqual(items, [first, second])

    def test_complete_draft_is_reused_without_rebuilding(self):
        self.assertTrue(self.plan(releases=[self.record(draft=True)])["reuse"])

    def test_pending_draft_reserves_build_before_other_release(self):
        draft = self.record("1.0.0-beta.2", draft=True, prerelease=True)
        for version in ("1.0.0-beta.1", "1.0.0-beta.3", "1.0.0"):
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "재실행"):
                self.plan(version, [draft])
        self.assertEqual(self.plan("1.0.0-beta.2", [draft])["build"], 61)
        self.assertTrue(self.plan("1.0.0-beta.2", [draft])["reuse"])

    def test_release_published_before_feed_failure_is_reused(self):
        self.assertTrue(self.plan(releases=[self.record()])["reuse"])
        with self.assertRaisesRegex(ValueError, "재실행"):
            self.plan("1.1.0", [self.record()])

    def test_older_workflow_retry_keeps_newer_feed_entry(self):
        self.publish()
        self.publish({**self.metadata, "version": "1.1.0", "build": 62})
        before = self.feed.read_bytes()
        self.publish()
        self.assertEqual(self.feed.read_bytes(), before)

    def test_changed_archive_is_rejected_without_changing_feed(self):
        self.publish()
        before = self.feed.read_bytes()
        self.archive.write_bytes(b"different bytes!")
        with self.assertRaisesRegex(ValueError, "업데이트 파일"):
            self.publish()
        self.assertEqual(self.feed.read_bytes(), before)

    def test_cannot_replace_published_version(self):
        self.publish()
        with self.assertRaisesRegex(ValueError, "이미 공개"):
            self.publish({**self.metadata, "build": 62})

    def test_deleted_release_is_not_silently_recreated(self):
        self.publish()
        with self.assertRaisesRegex(ValueError, "사라졌"):
            self.plan()

    def test_new_build_and_version_must_both_advance(self):
        self.publish()
        for version, build in (("1.1.0", 61), ("0.9.0", 62)):
            with self.subTest(version=version, build=build), self.assertRaises(ValueError):
                self.publish({**self.metadata, "version": version, "build": build})

    def test_key_rotation_and_foreign_urls_are_rejected(self):
        self.publish()
        _, items = release.read_feed(self.feed)
        other_key = base64.b64encode(b"x" * 32).decode()
        with self.assertRaises(ValueError):
            release.plan(items, [self.record()], "v1.1.0", 60, other_key)
        self.feed.write_text(self.feed.read_text().replace("github.com/kimchanhyung98/taskbar/releases/download", "example.org"))
        with self.assertRaises(ValueError):
            release.read_feed(self.feed)

    def test_malformed_feed_is_not_first_release(self):
        self.feed.write_text("<html>upstream error</html>")
        with self.assertRaises(ValueError):
            self.plan()

    def test_only_stable_and_beta_canonical_versions_are_accepted(self):
        for value in ("1.0.0-alpha.1", "1.0.0-beta.0", "1.0.0-beta.01", "1.0.0-beta.-1",
                      "1.0.0-beta.1+build", "01.0.0", "1.0", "1.0.0\n", "../1.0.0"):
            with self.subTest(version=value), self.assertRaises(ValueError):
                self.plan(value)
        with self.assertRaises(ValueError):
            self.plan(releases=[self.record(prerelease=True)])

    def test_metadata_validation_rejects_invalid_numbers_and_keys(self):
        for field, value in (("build", True), ("build", 0), ("length", -1), ("publicKey", "bad"),
                             ("signature", KEY), ("sha256", "bad"), ("minimumSystemVersion", "unknown"),
                             ("archiveFormat", "pkg")):
            data = copy.deepcopy(self.metadata)
            data[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                release.validate_metadata(data)

    def test_first_beta_exceeds_local_preparation_build(self):
        result = release.plan([], [], "v1.0.0-beta.1", 62, KEY)
        self.assertEqual(result, {"version": "1.0.0-beta.1", "build": 63,
                                  "reuse": False, "prerelease": True, "archiveFormat": "dmg"})

    def test_dmg_release_preserves_legacy_zip_and_retry_uses_original_format(self):
        legacy = {**self.metadata, "version": "1.0.0-beta.1", "build": 63, "archiveFormat": "zip"}
        self.archive = self.archive.with_suffix(".zip")
        self.archive.write_bytes(b"verified package")
        self.publish(legacy)
        original = ET.parse(self.feed).find("channel/item")
        original.tail = None
        before = ET.tostring(original)
        planned = self.plan("1.0.0-beta.1", [self.record("1.0.0-beta.1", prerelease=True)])
        self.assertEqual((planned["build"], planned["archiveFormat"], planned["reuse"]), (63, "zip", True))
        self.archive = self.archive.with_suffix(".dmg")
        self.publish({**self.metadata, "version": "1.0.0-beta.2", "build": 64})
        root, items = release.read_feed(self.feed)
        preserved = root.find("channel/item")
        preserved.tail = None
        self.assertEqual(ET.tostring(preserved), before)
        self.assertEqual([item["archiveFormat"] for item in items], ["zip", "dmg"])
        self.assertTrue(root.findall("channel/item/enclosure")[1].get("url").endswith(".dmg"))
        self.archive = self.archive.with_suffix(".zip")
        before_retry = self.feed.read_bytes()
        self.publish(legacy)
        self.assertEqual(self.feed.read_bytes(), before_retry)

    def test_archive_format_cannot_change_for_a_published_version(self):
        self.publish()
        self.archive = self.archive.with_suffix(".zip")
        self.archive.write_bytes(b"verified package")
        with self.assertRaisesRegex(ValueError, "이미 공개"):
            self.publish({**self.metadata, "archiveFormat": "zip"})

    def test_legacy_manifest_without_format_still_means_zip(self):
        legacy = {key: value for key, value in self.metadata.items() if key != "archiveFormat"}
        self.assertEqual(release.validate_metadata(legacy)["archiveFormat"], "zip")

    def test_beta_sequence_then_stable_preserves_channels_and_history(self):
        versions = ["1.0.0-beta.1", "1.0.0-beta.2", "1.0.0-beta.10", "1.0.0", "1.0.1-beta.1"]
        records = []
        for build, version in enumerate(versions, start=61):
            prerelease = "-beta." in version
            with self.subTest(version=version):
                planned = self.plan(version, records)
                self.assertEqual((planned["build"], planned["prerelease"]), (build, prerelease))
                self.publish({**self.metadata, "version": version, "build": build})
                records.append(self.record(version, prerelease=prerelease))
        root, items = release.read_feed(self.feed)
        self.assertEqual([item["version"] for item in items], versions)
        self.assertEqual([item.findtext(f"{{{release.SPARKLE}}}channel") for item in root.findall("channel/item")],
                         ["beta", "beta", "beta", None, "beta"])
        before = self.feed.read_bytes()
        self.publish({**self.metadata, "version": versions[0], "build": 61})
        self.assertEqual(self.feed.read_bytes(), before)
        self.assertEqual(self.plan(versions[0], records)["build"], 61)

    def test_beta_cannot_follow_its_stable_version(self):
        self.publish()
        with self.assertRaisesRegex(ValueError, "높은 버전"):
            self.plan("1.0.0-beta.2", [self.record()])
        with self.assertRaisesRegex(ValueError, "높아야"):
            self.publish({**self.metadata, "version": "1.0.0-beta.2", "build": 62})

    def test_github_prerelease_flag_must_match_tag_for_draft_and_public_release(self):
        for draft in (False, True):
            for version, prerelease in (("1.0.0", True), ("1.0.0-beta.1", False)):
                with self.subTest(draft=draft, version=version), self.assertRaisesRegex(ValueError, "시험판 표시"):
                    self.plan(version, [self.record(version, draft, prerelease)])

    def test_beta_draft_and_published_retry_reuse_original_files(self):
        for draft in (False, True):
            with self.subTest(draft=draft):
                planned = self.plan("1.0.0-beta.1", [self.record("1.0.0-beta.1", draft, True)])
                self.assertTrue(planned["reuse"])
                self.assertTrue(planned["prerelease"])
        with self.assertRaisesRegex(ValueError, "재실행"):
            self.plan("1.0.0-beta.2", [self.record("1.0.0-beta.1", prerelease=True)])

    def test_feed_channels_must_match_each_version_exactly(self):
        for version, channels in (("1.0.0", ["beta"]), ("1.0.0", [""]),
                                  ("1.0.0-beta.1", []), ("1.0.0-beta.1", ["stable"]),
                                  ("1.0.0-beta.1", ["beta", "beta"])):
            with self.subTest(version=version, channels=channels):
                self.feed.unlink(missing_ok=True)
                self.publish({**self.metadata, "version": version})
                root = ET.parse(self.feed).getroot()
                item = root.find("channel/item")
                for channel in item.findall(f"{{{release.SPARKLE}}}channel"):
                    item.remove(channel)
                for channel in channels:
                    ET.SubElement(item, f"{{{release.SPARKLE}}}channel").text = channel
                ET.ElementTree(root).write(self.feed)
                with self.assertRaisesRegex(ValueError, "채널"):
                    release.read_feed(self.feed)


if __name__ == "__main__":
    unittest.main()
