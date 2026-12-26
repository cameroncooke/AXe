"""Every axe release ships the AXe app: the rules the release leans on to build, sign and offer it."""
import importlib.util
import os
import stat
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REMOTE_APP = ROOT / "scripts" / "remote-app.sh"
WORKFLOW = (ROOT / ".github" / "workflows" / "release-shared.yml").read_text()
RELEASE = (ROOT / "scripts" / "release.sh").read_text()
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"

spec = importlib.util.spec_from_file_location("remote_app_appcast", ROOT / "scripts" / "remote-app-appcast.py")
appcast = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appcast)

NOTES = """## What's Changed

### Added

- **AXe for Mac**: a menu bar app for `axe remote`, with [its own page](https://axe-cli.com/remote)
  and a second line.
- Text with <angle brackets> & an ampersand.

```bash
axe remote status --json   # <both>
```

---

## Installation

### Homebrew

brew install axe
"""


def remote_app(*arguments, **environment):
    return subprocess.run([str(REMOTE_APP), *arguments], capture_output=True, text=True, env=dict(os.environ, **environment))


class AppcastTests(unittest.TestCase):
    def item(self, **changes):
        fields = dict(version="1.0", build="2.4.0.1", url="https://example.com/v2.4.0/AXe.dmg",
                      ed_signature="c2ln", length=1234, notes=NOTES)
        fields.update(changes)
        return ET.fromstring(appcast.appcast(**fields)).find("channel/item")

    def test_offers_the_build_the_app_compares_and_the_version_people_see(self):
        item = self.item()
        self.assertEqual(item.find(SPARKLE + "version").text, "2.4.0.1")
        self.assertEqual(item.find(SPARKLE + "shortVersionString").text, "1.0")
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get("url"), "https://example.com/v2.4.0/AXe.dmg")
        self.assertEqual(enclosure.get(SPARKLE + "edSignature"), "c2ln")
        self.assertEqual(enclosure.get("length"), "1234")

    def test_notes_are_the_changes_and_not_how_to_install_axe(self):
        notes = self.item().find("description").text
        self.assertIn("<h3>Added</h3>", notes)
        self.assertIn('<b>AXe for Mac</b>: a menu bar app for <code>axe remote</code>, with '
                      '<a href="https://axe-cli.com/remote">its own page</a> and a second line.', notes)
        self.assertIn("&lt;angle brackets&gt; &amp; an ampersand", notes)
        self.assertIn("<pre>axe remote status --json   # &lt;both&gt;</pre>", notes)
        for absent in ("What's Changed", "Installation", "Homebrew", "brew install", "---", "```"):
            self.assertNotIn(absent, notes)

    def test_a_release_with_no_notes_has_no_description(self):
        self.assertIsNone(self.item(notes="").find("description"))

    def test_refuses_what_an_installed_app_could_not_use(self):
        for changes in (dict(url="http://example.com/AXe.dmg"), dict(version="1.0-beta.1"), dict(version="1"),
                        dict(build="2.4.0"), dict(build="2.4.0-beta.1")):
            with self.assertRaises(SystemExit, msg=changes):
                self.item(**changes)

    def test_signs_the_archive_with_the_tool_and_key_it_is_given(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            (folder / "AXe.dmg").write_bytes(b"an archive")
            tool = folder / "sign_update"
            tool.write_text('#!/bin/sh\necho "$@" > "$(dirname "$0")/asked"\n'
                            'echo \'sparkle:edSignature="QUJD" length="10"\'\n')
            tool.chmod(tool.stat().st_mode | stat.S_IEXEC)
            done = subprocess.run(
                ["/usr/bin/python3", str(ROOT / "scripts" / "remote-app-appcast.py"), "--version", "1.0", "--build", "2.4.0.1",
                 "--archive", str(folder / "AXe.dmg"), "--url", "https://example.com/AXe.dmg",
                 "--sign-update", str(tool), "--key-file", str(folder / "key"), "--out", str(folder / "appcast.xml")],
                capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual((folder / "asked").read_text().split(), ["--ed-key-file", str(folder / "key"), str(folder / "AXe.dmg")])
            enclosure = ET.parse(folder / "appcast.xml").getroot().find("channel/item/enclosure")
            self.assertEqual((enclosure.get(SPARKLE + "edSignature"), enclosure.get("length")), ("QUJD", "10"))


class VersionTests(unittest.TestCase):
    def test_a_prerelease_is_a_lower_build_than_its_release_so_it_updates_to_the_release(self):
        for axe, build in (("2.4.0", "2.4.0.1"), ("2.4.0-beta.1", "2.4.0.0"), ("0.0.0-staging.42", "0.0.0.0")):
            self.assertEqual(remote_app("build", axe).stdout.strip(), build)
        self.assertNotEqual(remote_app("build", "two").returncode, 0)

    def test_the_axe_inside_names_the_release_and_a_staging_build_names_its_commit(self):
        for said, version, right in (("v2.4.0", "2.4.0", True), ("v2.4.0-beta.1", "2.4.0-beta.1", True),
                                     ("v2.3.0-39-g2399469", "2.4.0", False),
                                     ("v2.3.0-39-g2399469", "0.0.0-staging.209", True),
                                     ("", "0.0.0-staging.209", False)):
            self.assertEqual(remote_app("axe-is-version", said, version).returncode == 0, right, (said, version))

    def test_the_version_people_see_is_the_apps_own_and_not_the_version_of_axe(self):
        with tempfile.TemporaryDirectory() as folder:
            file = Path(folder) / "version.yml"
            file.write_text('settings:\n  base:\n    MARKETING_VERSION: "1.2"\n')
            self.assertEqual(remote_app("version", AXE_REMOTE_VERSION_FILE=str(file)).stdout.strip(), "1.2")
            file.write_text('settings:\n  base:\n    MARKETING_VERSION: "soon"\n')
            self.assertNotEqual(remote_app("version", AXE_REMOTE_VERSION_FILE=str(file)).returncode, 0)
        # The app is built with the same file, and nothing in the build gives it another version.
        self.assertIn("- version.yml", (ROOT / "AXeRemote/project.yml").read_text())
        self.assertNotIn("MARKETING_VERSION", (ROOT / "AXeRemote/build-app.sh").read_text())

    def test_a_release_stops_while_the_app_is_still_the_last_releases_version(self):
        self.assertLess(RELEASE.index("Every release ships a new app: raise its version"), RELEASE.index('run git tag -a "$TAG_NAME"'))


class UpdateKeyTests(unittest.TestCase):
    def test_a_missing_key_stops_the_release_and_says_where_the_steps_are(self):
        with tempfile.TemporaryDirectory() as folder:
            done = remote_app("check-update-key", AXE_REMOTE_UPDATE_KEY_FILE=str(Path(folder) / "update-key.pub"))
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("update key is not set up", done.stderr)
        self.assertIn("AXeRemote/README.md", done.stderr)

    def test_what_is_not_a_key_is_refused(self):
        with tempfile.TemporaryDirectory() as folder:
            key = Path(folder) / "update-key.pub"
            key.write_text("not a key\n")
            self.assertNotEqual(remote_app("check-update-key", AXE_REMOTE_UPDATE_KEY_FILE=str(key)).returncode, 0)
            key.write_text("ZHJ5IHJ1biBvbmx5LCBub3QgYW4gdXBkYXRlIGtleS4=\n")
            self.assertEqual(remote_app("check-update-key", AXE_REMOTE_UPDATE_KEY_FILE=str(key)).returncode, 0)

    def test_publishing_needs_the_private_half(self):
        with tempfile.TemporaryDirectory() as folder:
            key = Path(folder) / "update-key.pub"
            key.write_text("ZHJ5IHJ1biBvbmx5LCBub3QgYW4gdXBkYXRlIGtleS4=\n")
            done = remote_app("check-update-key", "--private", AXE_REMOTE_UPDATE_KEY_FILE=str(key), SPARKLE_PRIVATE_KEY="")
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("SPARKLE_PRIVATE_KEY is not set", done.stderr)


class WorkflowTests(unittest.TestCase):
    def position(self, step):
        self.assertEqual(WORKFLOW.count(f"- name: {step}\n"), 1, step)
        return WORKFLOW.index(f"- name: {step}\n")

    def test_the_key_is_checked_before_anything_is_built(self):
        self.assertLess(self.position("Check the AXe app's update key"), self.position("Restore runtime Frameworks cache"))

    def test_the_app_is_built_around_the_axe_that_was_staged_and_verified(self):
        self.assertLess(self.position("Verify staged release payload"), self.position("Package - the AXe app"))
        self.assertLess(self.position("Package - the AXe app"), self.position("Smoke test the AXe app"))
        self.assertIn('--stage-dir "$RUNNER_TEMP/release-stage"\n            --version "${{ steps.context.outputs.version }}"\n'
                      '            --dmg AXe.dmg', WORKFLOW)

    def test_the_app_and_its_appcast_are_published_with_the_release(self):
        self.assertLess(self.position("Smoke test the AXe app"), self.position("Write the AXe app's appcast"))
        self.assertLess(self.position("Write the AXe app's appcast"), self.position("Publish GitHub release"))
        self.assertIn("RELEASE_ARGS+=(--asset AXe.dmg)", WORKFLOW)
        self.assertIn("RELEASE_ARGS+=(--asset appcast.xml)", WORKFLOW)

    def test_only_a_full_production_release_writes_an_appcast(self):
        step = WORKFLOW[self.position("Write the AXe app's appcast"):self.position("Upload build artifacts")]
        self.assertIn("steps.context.outputs.publishRelease == 'true' && steps.context.outputs.channel == 'production' "
                      "&& steps.context.outputs.prerelease == 'false'", step)

    def test_the_release_script_checks_the_key_before_it_tags(self):
        self.assertLess(RELEASE.index("scripts/remote-app.sh check-update-key"), RELEASE.index('run git tag -a "$TAG_NAME"'))


if __name__ == "__main__":
    unittest.main()
