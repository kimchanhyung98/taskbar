"""임시 파일·명령 대역과 실제 ad hoc 서명으로 패키징·설치 보호 조건 검사."""

import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPTS = Path(__file__).resolve().parents[1]


class ReleaseToolTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("TASKBAR_")}

    def run_script(self, name, *args, env=None):
        return subprocess.run(["bash", str(SCRIPTS / name), *map(str, args)],
                              env={**self.env, **(env or {})}, text=True, capture_output=True)

    def write_archives(self, version):
        lines = []
        for suffix in ("zip", "dmg", "app.dSYM.zip"):
            path = self.root / f"Taskbar-{version}.{suffix}"
            path.write_bytes(suffix.encode())
            lines.append(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n")
        manifest = self.root / f"Taskbar-{version}.sha256"
        manifest.write_text("".join(lines))
        return manifest

    def test_hash_check_accepts_stable_and_beta_and_rejects_changed_file(self):
        for version in ("1.0.0", "1.0.0-beta.1"):
            with self.subTest(version=version):
                self.write_archives(version)
                result = self.run_script("verify_release_hashes.sh", version, self.root)
                self.assertEqual(result.returncode, 0, result.stderr)
                (self.root / f"Taskbar-{version}.zip").write_bytes(b"changed")
                self.assertNotEqual(self.run_script("verify_release_hashes.sh", version, self.root).returncode, 0)

    def test_hash_manifest_cannot_substitute_other_paths(self):
        manifest = self.write_archives("1.0.0-beta.1")
        before = manifest.read_text()
        manifest.write_text(before.replace("Taskbar-1.0.0-beta.1.zip", "../different.zip"))
        result = self.run_script("verify_release_hashes.sh", "1.0.0-beta.1", self.root)
        self.assertNotEqual(result.returncode, 0)

    def test_invalid_version_inputs_fail_before_building(self):
        for version in ("01.0.0", "1.0.0-beta.0", "1.0.0-beta.01", "1.0.0-rc.1", "../1.0.0"):
            with self.subTest(version=version):
                self.assertEqual(self.run_script("verify_release_hashes.sh", version, self.root).returncode, 2)
                result = self.run_script("package_release.sh", self.root,
                                         env={"TASKBAR_RELEASE_VERSION": version, "TASKBAR_RELEASE_BUILD": "63"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("set a version", result.stderr)
        result = self.run_script("package_release.sh", self.root, env={"TASKBAR_RELEASE_VERSION": "1.0.0-beta.1"})
        self.assertIn("set a version", result.stderr)

    def test_notarization_requires_explicit_identity_before_building(self):
        result = self.run_script("package_release.sh", "--notarize", self.root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("requires a Developer ID Application", result.stderr)

    def test_signing_requires_framework_nested_code_team_runtime_and_entitlement(self):
        app = self.root / "Taskbar.app"
        framework = app / "Contents/Frameworks/Sparkle.framework"
        version = framework / "Versions/Current"
        stub = r'''
source "$1"
codesign() {
  if [[ "$1" == --force ]]; then
    [[ " $* " == *' --options runtime '* ]] || return 1
    printf '%s\n' "${@: -1}" >> "$SIGN_LOG"
    return 0
  fi
  if [[ "$1" == --verify ]]; then return 0; fi
  if [[ "$1" == -dvvv ]]; then
    if [[ "$CASE" == team && "$2" == *.framework ]]; then echo 'TeamIdentifier=OTHER'; else echo 'TeamIdentifier=TEAM'; fi
    if [[ "$CASE" != runtime ]]; then echo 'CodeDirectory flags=0x10000(runtime)'; fi
    return 0
  fi
  if [[ "$CASE" == entitlement ]]; then
    echo '<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><false/></dict></plist>'
  else
    echo '<plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>'
  fi
}
sign_release_app "$2" 'Developer ID Application: Test (TEAM)' "$3" || exit 1
'''
        for case in ("framework", "nested", "team", "runtime", "entitlement", "valid"):
            with self.subTest(case=case):
                shutil.rmtree(app, ignore_errors=True)
                app.mkdir()
                if case != "framework":
                    (version / "Updater.app").mkdir(parents=True)
                if case not in ("framework", "nested"):
                    (version / "Autoupdate").touch()
                log = self.root / f"{case}.log"
                result = subprocess.run(["bash", "-c", stub, "test", str(SCRIPTS / "lib/release_binary.sh"),
                                         str(app), str(self.root / "entitlements.plist")],
                                        env={**self.env, "CASE": case, "SIGN_LOG": str(log)}, text=True, capture_output=True)
                if case == "valid":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(log.read_text().splitlines(),
                                     list(map(str, (version / "Updater.app", version / "Autoupdate", framework, app))))
                else:
                    self.assertNotEqual(result.returncode, 0, case)

    @unittest.skipUnless(sys.platform == "darwin", "macOS codesign과 dyld 필요")
    def test_adhoc_signed_app_can_load_its_framework(self):
        app = self.root / "Taskbar.app"
        framework = app / "Contents/Frameworks/Sparkle.framework"
        version = framework / "Versions/A"
        updater = version / "Updater.app"
        for bundle, executable, package_type, identifier in (
            (app, "Taskbar", "APPL", "test.taskbar.signing"),
            (updater, "Updater", "APPL", "test.taskbar.signing.updater"),
        ):
            (bundle / "Contents/MacOS").mkdir(parents=True)
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleExecutable": executable, "CFBundleIdentifier": identifier,
                "CFBundlePackageType": package_type, "CFBundleVersion": "1",
            }))
        (version / "Resources").mkdir()
        (version / "Resources/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleExecutable": "Sparkle", "CFBundleIdentifier": "test.taskbar.signing.sparkle",
            "CFBundlePackageType": "FMWK", "CFBundleVersion": "1",
        }))
        (framework / "Versions/Current").symlink_to("A")
        (framework / "Sparkle").symlink_to("Versions/Current/Sparkle")
        (framework / "Resources").symlink_to("Versions/Current/Resources")
        library = self.root / "library.c"
        library.write_text("int probe_value(void) { return 42; }\n")
        main = self.root / "main.c"
        main.write_text('#include <dlfcn.h>\n#include <stdio.h>\n'
                        'int main(int argc, char **argv) {\n'
                        'void *h = dlopen(argv[1], RTLD_NOW);\n'
                        'if (!h) { fprintf(stderr, "%s\\n", dlerror()); return 1; }\n'
                        'int (*value)(void) = dlsym(h, "probe_value");\n'
                        'return value && value() == 42 ? 0 : 2; }\n')
        binary = app / "Contents/MacOS/Taskbar"
        subprocess.run(["xcrun", "clang", "-dynamiclib", str(library), "-o", str(version / "Sparkle")],
                       check=True, capture_output=True)
        subprocess.run(["xcrun", "clang", str(main), "-o", str(binary)], check=True, capture_output=True)
        shutil.copy2(binary, updater / "Contents/MacOS/Updater")
        shutil.copy2(binary, version / "Autoupdate")
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(binary)],
                       check=True, capture_output=True)
        entitlements = self.root / "entitlements.plist"
        entitlements.write_bytes(plistlib.dumps({"com.apple.security.automation.apple-events": True}))
        result = subprocess.run(["bash", "-c", 'source "$1"; sign_release_app "$2" - "$3"', "test",
                                 str(SCRIPTS / "lib/release_binary.sh"), str(app), str(entitlements)],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        result = subprocess.run([str(binary), str(framework / "Sparkle")], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_install_rejects_other_app_and_symlink_before_build_and_preserves_destination(self):
        project = self.root / "project"
        scripts = project / "Scripts"
        (scripts / "lib").mkdir(parents=True)
        shutil.copy2(SCRIPTS / "install_local_release.sh", scripts)
        shutil.copy2(SCRIPTS / "lib/release_binary.sh", scripts / "lib")
        commands = self.root / "commands"
        commands.mkdir()
        marker = self.root / "build-called"
        command = commands / "xcodebuild"
        command.write_text('#!/bin/bash\ntouch "$BUILD_MARKER"\nexit 97\n')
        command.chmod(0o755)
        target_dir = self.root / "install"
        target_dir.mkdir()
        destination = target_dir / "Taskbar.app"
        for case in ("other", "symlink", "same", "absent"):
            with self.subTest(case=case):
                if destination.is_symlink():
                    destination.unlink()
                else:
                    shutil.rmtree(destination, ignore_errors=True)
                marker.unlink(missing_ok=True)
                if case == "symlink":
                    destination.symlink_to(project, target_is_directory=True)
                elif case != "absent":
                    (destination / "Contents").mkdir(parents=True)
                    bundle_id = "io.github.kimchanhyung98.taskbar" if case == "same" else "other.app"
                    (destination / "Contents/Info.plist").write_bytes(plistlib.dumps(
                        {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": "Taskbar"}))
                result = subprocess.run(["bash", str(scripts / "install_local_release.sh"), str(target_dir)],
                                        env={**self.env, "PATH": str(commands) + os.pathsep + self.env["PATH"],
                                             "BUILD_MARKER": str(marker)}, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(marker.exists(), case in ("same", "absent"))
                if case == "symlink":
                    self.assertTrue(destination.is_symlink())
                elif case != "absent":
                    self.assertEqual(plistlib.loads((destination / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"], bundle_id)


if __name__ == "__main__":
    unittest.main()
