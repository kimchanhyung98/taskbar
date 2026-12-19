"""임시 파일·명령 대역과 실제 ad hoc 서명으로 패키징·설치 보호 조건 검사."""

import hashlib
import os
import plistlib
import re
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
        for suffix in ("dmg", "app.dSYM.zip"):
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
                (self.root / f"Taskbar-{version}.dmg").write_bytes(b"changed")
                self.assertNotEqual(self.run_script("verify_release_hashes.sh", version, self.root).returncode, 0)

    def test_hash_manifest_cannot_substitute_other_paths(self):
        manifest = self.write_archives("1.0.0-beta.1")
        before = manifest.read_text()
        manifest.write_text(before.replace("Taskbar-1.0.0-beta.1.dmg", "../different.dmg"))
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

    def test_release_lookup_failure_stops_before_publishing(self):
        workflow = (SCRIPTS.parent / ".github/workflows/release.yml").read_text()
        match = re.search(r"      - name: Publish complete draft\n        run: \|\n((?:          .*\n|\n)+)", workflow)
        self.assertIsNotNone(match)
        step = "\n".join(line[10:] for line in match.group(1).splitlines())
        stub = r'''
gh() {
  if [[ "$2" == view ]]; then
    [[ "$CASE" != failure ]] || return 7
    echo "$CASE"
  else
    echo edit >> "$CALL_LOG"
  fi
}
'''
        for case in ("true", "false", "failure"):
            with self.subTest(case=case):
                log = self.root / f"{case}.log"
                result = subprocess.run(["bash", "-e", "-c", stub + step],
                                        env={**self.env, "CASE": case, "CALL_LOG": str(log),
                                             "RELEASE_TAG": "v1.0.0-beta.1", "TASKBAR_RELEASE_PRERELEASE": "true",
                                             "TASKBAR_RELEASE_LATEST": "false"}, text=True, capture_output=True)
                self.assertEqual(result.returncode == 0, case != "failure", result.stderr)
                self.assertEqual(log.exists(), case == "true")

    def test_reused_dmg_requires_expected_signer_timestamp_and_notarization(self):
        workflow = (SCRIPTS.parent / ".github/workflows/release.yml").read_text()
        section = workflow.split("      - name: Reuse uploaded release files\n", 1)[1].split("      - name:", 1)[0]
        step = "\n".join(line[10:] for line in section.split("        run: |\n", 1)[1].splitlines())
        stub = r'''
gh() { return 0; }
codesign() {
  if [[ "$1" == --verify ]]; then [[ "$CASE" != signature ]]; return; fi
  if [[ "$CASE" == team ]]; then echo 'TeamIdentifier=OTHER'; else echo 'TeamIdentifier=TEAM123456'; fi
  if [[ "$CASE" != authority ]]; then echo 'Authority=Developer ID Application: Test (TEAM123456)'; fi
  if [[ "$CASE" != timestamp ]]; then echo 'Timestamp=Dec 8, 2026'; fi
}
xcrun() { [[ "$CASE" != notarization ]]; }
spctl() { [[ "$CASE" != gatekeeper ]]; }
'''
        for case in ("valid", "signature", "team", "authority", "timestamp", "notarization", "gatekeeper"):
            with self.subTest(case=case):
                result = subprocess.run(["bash", "-e", "-c", stub + step], cwd=self.root,
                                        env={**self.env, "CASE": case, "APPLE_TEAM_ID": "TEAM123456",
                                             "RELEASE_TAG": "v1.0.0-beta.1", "TASKBAR_RELEASE_VERSION": "1.0.0-beta.1",
                                             "TASKBAR_RELEASE_ARCHIVE_FORMAT": "dmg"},
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode == 0, case == "valid", result.stderr)

    def test_reused_app_must_match_release_and_detaches_on_failure(self):
        shutil.copy2(SCRIPTS / "lib/release_binary.sh", self.root)
        workflow = (SCRIPTS.parent / ".github/workflows/release.yml").read_text()
        section = workflow.split("      - name: Verify update signature and prepare feed\n", 1)[1]
        verification = section.split("        run: |\n", 1)[1].split("          signature=", 1)[0]
        step = "\n".join(line[10:] for line in verification.splitlines())
        plist = self.root / "taskbar-release-app/Taskbar.app/Contents/Info.plist"
        plist.parent.mkdir(parents=True)
        metadata = {"CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "65",
                    "SUPublicEDKey": "test-public-key", "TaskbarReleaseChannel": "beta",
                    "LSMinimumSystemVersion": "12.0"}
        mismatches = {"version": "CFBundleShortVersionString", "build": "CFBundleVersion",
                      "key": "SUPublicEDKey", "channel": "TaskbarReleaseChannel"}
        stub = r'''
hdiutil() { echo "$1" >> "$CALL_LOG"; }
codesign() {
  [[ "$*" == *'certificate leaf[subject.OU] = "TEAM123456"'* ]] || return 1
  [[ "$*" == *'identifier "io.github.kimchanhyung98.taskbar"'* ]] || return 1
  [[ "$CASE" != signature ]]
}
xcrun() { [[ "$CASE" != notarization ]]; }
spctl() { [[ "$CASE" != gatekeeper ]]; }
'''
        for case in ("valid", "signature", "notarization", "gatekeeper", *mismatches):
            with self.subTest(case=case):
                values = dict(metadata)
                if case in mismatches:
                    values[mismatches[case]] = "mismatch"
                plist.write_bytes(plistlib.dumps(values))
                log = self.root / f"{case}.log"
                result = subprocess.run(["bash", "-e", "-c", stub + step], cwd=self.root,
                                        env={**self.env, "CASE": case, "CALL_LOG": str(log),
                                             "RUNNER_TEMP": str(self.root), "APPLE_TEAM_ID": "TEAM123456",
                                             "TASKBAR_RELEASE_VERSION": "1.0.0-beta.3", "TASKBAR_RELEASE_BUILD": "65",
                                             "TASKBAR_RELEASE_PRERELEASE": "true", "TASKBAR_RELEASE_ARCHIVE_FORMAT": "dmg",
                                             "TASKBAR_SPARKLE_PUBLIC_KEY": "test-public-key"},
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode == 0, case == "valid", result.stderr)
                self.assertEqual(log.read_text().splitlines(), ["attach", "detach"])

    def test_dmg_detach_retries_only_when_busy_and_never_forces(self):
        stub = r'''
source "$1"
calls=0
hdiutil() {
  [[ "$#" -eq 2 && "$1" == detach && "$2" == "/test volume" ]] || return 99
  calls=$((calls + 1))
  echo "$calls"
  if [[ "$calls" -le "$BUSY" ]]; then return 16; fi
  return "$RESULT"
}
sleep() { [[ "$1" == "$calls" ]]; }
detach_release_dmg "/test volume"
'''
        for busy, result, attempts, code in [(0, 0, 1, 0), (2, 0, 3, 0), (0, 1, 1, 1), (5, 0, 5, 16)]:
            with self.subTest(busy=busy, result=result):
                run = subprocess.run(["bash", "-eu", "-c", stub, "test", str(SCRIPTS / "lib/release_binary.sh")],
                                     env={**self.env, "BUSY": str(busy), "RESULT": str(result)},
                                     text=True, capture_output=True)
                self.assertEqual(run.returncode, code, run.stderr)
                self.assertEqual(run.stdout.splitlines(), [str(i + 1) for i in range(attempts)])

    def test_notarization_retries_upload_only_and_preserves_submission_id(self):
        source = (SCRIPTS / "package_release.sh").read_text()
        function = "notarize_file() {" + source.split("notarize_file() {", 1)[1].split("\n}\n", 1)[0] + "\n}\n"
        stub = r'''
die() { echo "$*" >&2; exit 1; }
xcrun() {
  echo "$2" >> "$DD/calls"
  if [[ "$2" == submit ]]; then
    local count
    count="$(grep -c '^submit$' "$DD/calls")"
    [[ "$CASE" != upload-failure ]] || return 7
    [[ "$CASE" != retry || "$count" -gt 1 ]] || return 7
    echo '{"id":"test-submission"}'
  else
    [[ "$CASE" != wait-failure ]] || return 8
    if [[ "$CASE" == rejected ]]; then echo '{"status":"Invalid"}'; else echo '{"status":"Accepted"}'; fi
  fi
}
notary_profile=test-profile
'''
        for case in ("accepted", "retry", "upload-failure", "wait-failure", "rejected"):
            with self.subTest(case=case):
                directory = self.root / case
                directory.mkdir()
                result = subprocess.run(["bash", "-e", "-c", stub + function + '\nnotarize_file "test.zip"'],
                                        env={**self.env, "CASE": case, "DD": str(directory)}, text=True, capture_output=True)
                calls = (directory / "calls").read_text().splitlines()
                self.assertEqual(calls.count("submit"), 3 if case == "upload-failure" else 2 if case == "retry" else 1)
                self.assertEqual(calls.count("wait"), 0 if case == "upload-failure" else 1)
                self.assertEqual(result.returncode == 0, case in ("accepted", "retry"), result.stderr)
                if case != "upload-failure":
                    self.assertIn("Notarization submission ID: test-submission", result.stdout)
                    self.assertIn("test-submission", (directory / "taskbar-notary-test.zip-submit.json").read_text())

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
        (version / "XPCServices").mkdir()
        (framework / "XPCServices").symlink_to("Versions/Current/XPCServices")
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
        standalone = self.root / "Taskbar"
        subprocess.run(["xcrun", "clang", str(main), "-o", str(standalone)], check=True, capture_output=True)
        shutil.copy2(standalone, updater / "Contents/MacOS/Updater")
        shutil.copy2(standalone, version / "Autoupdate")
        result = subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(standalone)],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        standalone.rename(binary)
        entitlements = self.root / "entitlements.plist"
        entitlements.write_bytes(plistlib.dumps({"com.apple.security.automation.apple-events": True}))
        result = subprocess.run(["bash", "-c", 'source "$1"; sign_release_app "$2" - "$3"', "test",
                                 str(SCRIPTS / "lib/release_binary.sh"), str(app), str(entitlements)],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((version / "XPCServices").exists())
        self.assertFalse(os.path.lexists(framework / "XPCServices"))
        result = subprocess.run([str(binary), str(framework / "Sparkle")], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(sys.platform == "darwin", "macOS 실행 파일 경로 조회 필요")
    def test_development_process_lookup_finds_relative_launch_but_not_other_copy(self):
        script = (SCRIPTS / "build_and_run.sh").read_text()
        function = "pids_for_executable() {" + script.split("pids_for_executable() {", 1)[1].split("\n}\n", 1)[0] + "\n}\n"
        directory = self.root.resolve() / "development app"
        directory.mkdir()
        source = self.root / "wait.c"
        source.write_text('#include <stdio.h>\n#include <unistd.h>\n'
                          'int main(void) { puts("ready"); fflush(stdout); sleep(60); return 0; }\n')
        binary = directory / "Taskbar"
        subprocess.run(["xcrun", "clang", str(source), "-o", str(binary)], check=True, capture_output=True)
        other = self.root / "other"
        other.mkdir()
        shutil.copy2(binary, other / "Taskbar")
        linked = self.root / "linked app"
        linked.symlink_to(directory, target_is_directory=True)
        for executable, cwd, expected in ((str(binary), directory, True), ("./Taskbar", directory, True),
                                           ("./Taskbar", other, False)):
            with self.subTest(executable=executable, cwd=cwd):
                process = subprocess.Popen([executable], cwd=cwd, stdout=subprocess.PIPE, text=True)
                try:
                    self.assertEqual(process.stdout.readline().strip(), "ready")
                    for target in (binary, linked / "Taskbar"):
                        with self.subTest(target=target):
                            result = subprocess.run(["bash", "-e", "-c", function + '\npids_for_executable "$1"',
                                                     "test", str(target)], env=self.env, text=True, capture_output=True)
                            self.assertEqual(result.returncode, 0, result.stderr)
                            self.assertEqual(result.stdout.split(), [str(process.pid)] if expected else [])
                finally:
                    process.terminate()
                    process.wait()
                    process.stdout.close()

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

    @unittest.skipUnless(sys.platform == "darwin", "macOS 실행 파일 경로 조회 필요")
    def test_install_blocks_relative_launch_at_destination_but_not_other_copy(self):
        project = self.root / "project"
        scripts = project / "Scripts"
        (scripts / "lib").mkdir(parents=True)
        shutil.copy2(SCRIPTS / "install_local_release.sh", scripts)
        shutil.copy2(SCRIPTS / "lib/release_binary.sh", scripts / "lib")
        install = self.root / "install"
        app = install / "Taskbar.app"
        executable_directory = app / "Contents/MacOS"
        executable_directory.mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.kimchanhyung98.taskbar", "CFBundleExecutable": "Taskbar",
        }))
        source = self.root / "wait.c"
        source.write_text('#include <stdio.h>\n#include <unistd.h>\n'
                          'int main(void) { puts("ready"); fflush(stdout); sleep(60); return 0; }\n')
        binary = executable_directory / "Taskbar"
        subprocess.run(["xcrun", "clang", str(source), "-o", str(binary)], check=True, capture_output=True)
        original = binary.read_bytes()
        other = self.root / "other"
        other.mkdir()
        shutil.copy2(binary, other / "Taskbar")
        commands = self.root / "commands"
        commands.mkdir()
        command = commands / "xcodebuild"
        command.write_text('#!/bin/bash\ntouch "$BUILD_MARKER"\nexit 97\n')
        command.chmod(0o755)
        marker = self.root / "build-called"
        for directory in (executable_directory, other):
            with self.subTest(directory=directory):
                marker.unlink(missing_ok=True)
                process = subprocess.Popen(["./Taskbar"], cwd=directory, stdout=subprocess.PIPE, text=True)
                try:
                    self.assertEqual(process.stdout.readline().strip(), "ready")
                    result = subprocess.run(["bash", str(scripts / "install_local_release.sh"), str(install)],
                                            env={**self.env, "PATH": str(commands) + os.pathsep + self.env["PATH"],
                                                 "BUILD_MARKER": str(marker)}, text=True, capture_output=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(marker.exists(), directory == other, result.stderr)
                    self.assertEqual(binary.read_bytes(), original)
                finally:
                    process.terminate()
                    process.wait()
                    process.stdout.close()


if __name__ == "__main__":
    unittest.main()
