"""배포 전 현지화 검사가 소스의 서식 인자와 번들 안내 문구 누락을 검출하는지 확인."""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class ReleaseLocalizationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.script = root / "Scripts/check_localization.py"
        self.script.parent.mkdir()
        shutil.copyfile(ROOT / "Scripts/check_localization.py", self.script)
        self.resources = root / "Resources"
        self.resources.mkdir()
        shutil.copyfile(ROOT / "Resources/Info.plist", self.resources / "Info.plist")
        self.info = json.loads((ROOT / "Resources/InfoPlist.xcstrings").read_text())
        (root / "App").mkdir()

    def check(self, placeholder="%d", source="%d"):
        key = source + " times"
        (self.resources.parent / "App/Example.swift").write_text(f'String(format: String(localized: "{key}"), count)')
        translations = {lang: {"stringUnit": {"value": placeholder + suffix}}
                        for lang, suffix in (("en", " times"), ("ko", "회"), ("ja", " 回"))}
        catalog = {"strings": {key: {"localizations": translations}}}
        (self.resources / "Localizable.xcstrings").write_text(json.dumps(catalog))
        (self.resources / "InfoPlist.xcstrings").write_text(json.dumps(self.info))
        return subprocess.run([sys.executable, str(self.script)], text=True, capture_output=True)

    def test_all_translations_must_match_source_placeholder(self):
        valid = self.check()
        self.assertEqual(valid.returncode, 0, valid.stdout + valid.stderr)
        invalid = self.check("%@")
        self.assertEqual(invalid.returncode, 1)
        self.assertIn("%d times", invalid.stdout)

    def test_numbered_arguments_may_reorder_but_must_keep_their_types(self):
        for source, translation in [("%d", "%1$d"), ("%@ %% %d", "%2$d %% %1$@")]:
            with self.subTest(translation=translation):
                result = self.check(translation, source)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for translation in ["%2$@ %1$d", "%1$@ %3$d", "%1$@ %d", "%1$@ %1$d"]:
            with self.subTest(translation=translation):
                result = self.check(translation, "%@ %d")
                self.assertEqual(result.returncode, 1)
                self.assertIn("%@ %d times", result.stdout)

    def test_missing_usage_description_key_fails_even_with_all_other_translations(self):
        del self.info["strings"]["NSScreenCaptureUsageDescription"]
        invalid = self.check()
        self.assertEqual(invalid.returncode, 1)
        self.assertIn("NSScreenCaptureUsageDescription", invalid.stdout)
