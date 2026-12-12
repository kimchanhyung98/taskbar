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
        (root / "App/Example.swift").write_text('String(format: String(localized: "%d times"), count)')

    def check(self, placeholder="%d"):
        translations = {lang: {"stringUnit": {"value": placeholder + suffix}}
                        for lang, suffix in (("en", " times"), ("ko", "회"), ("ja", " 回"))}
        catalog = {"strings": {"%d times": {"localizations": translations}}}
        (self.resources / "Localizable.xcstrings").write_text(json.dumps(catalog))
        (self.resources / "InfoPlist.xcstrings").write_text(json.dumps(self.info))
        return subprocess.run([sys.executable, str(self.script)], text=True, capture_output=True)

    def test_all_translations_must_match_source_placeholder(self):
        valid = self.check()
        self.assertEqual(valid.returncode, 0, valid.stdout + valid.stderr)
        invalid = self.check("%@")
        self.assertEqual(invalid.returncode, 1)
        self.assertIn("%d times", invalid.stdout)

    def test_missing_usage_description_key_fails_even_with_all_other_translations(self):
        del self.info["strings"]["NSScreenCaptureUsageDescription"]
        invalid = self.check()
        self.assertEqual(invalid.returncode, 1)
        self.assertIn("NSScreenCaptureUsageDescription", invalid.stdout)
