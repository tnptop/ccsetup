import json
import os
import subprocess
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent


class InstallTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.config = self.home / ".config/zed"
        self.settings = self.config / "settings.json"
        self.keys = self.config / "keymap.json"
        self.backups = self.home / ".config/zed-backups"

    def invoke(self, *args, success=True):
        result = subprocess.run(
            [sys.executable, str(ROOT / "install.py"), "--skip-font", *args],
            env=dict(os.environ, HOME=str(self.home)),
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)

    def test_fresh_and_repeat(self):
        self.invoke("--dry-run")
        self.assertFalse(self.config.exists())
        self.invoke("--apply")
        settings = json.loads(self.settings.read_text())
        self.assertEqual(set(settings["agent"]), {"dock", "flexible", "default_width"})
        self.assertNotIn("agent_servers", settings)
        self.assertEqual(settings["edit_predictions"], {"allow_data_collection": "no"})
        self.assertFalse(settings["session"]["trust_all_worktrees"])
        self.assertTrue(settings["auto_install_extensions"]["lucide-icons"])
        theme = json.loads(
            (self.config / "themes/rex-charcoal-atelier.json").read_text()
        )
        self.assertEqual(settings["theme"]["dark"], theme["themes"][0]["name"])
        self.assertEqual(
            json.loads(self.keys.read_text()),
            json.loads((ROOT / "keymap.json").read_text()),
        )
        self.invoke("--apply")
        self.assertEqual(len(list(self.backups.iterdir())), 1)

    def test_merge_and_backup(self):
        self.config.mkdir(parents=True)
        original = b"""{ // keep local values
          "agent": {"tool_permissions":{"default":"confirm"}, "dock":"left"},
          "telemetry":{"diagnostics":false},
          "auto_install_extensions":{"emmet":false},
          "terminal":{"shell":"system"}, /* local */
          "edit_predictions":{"provider":"none"},
          "url":"https://example.org/a,}b/*keep*/",
        }"""
        self.settings.write_bytes(original)
        self.keys.write_text(
            '[{"context":"Editor && vim_mode == insert", "bindings":{"f2":"editor::Rename"}},]'
        )
        self.invoke("--apply")
        current = json.loads(self.settings.read_text())
        self.assertEqual(current["url"], "https://example.org/a,}b/*keep*/")
        self.assertEqual(current["agent"]["tool_permissions"], {"default": "confirm"})
        self.assertEqual(current["agent"]["dock"], "right")
        self.assertFalse(current["telemetry"]["diagnostics"])
        self.assertFalse(current["auto_install_extensions"]["emmet"])
        self.assertEqual(current["edit_predictions"]["provider"], "none")
        self.assertEqual(current["terminal"]["shell"], "system")
        bindings = json.loads(self.keys.read_text())[0]["bindings"]
        self.assertEqual(bindings, {"f2": "editor::Rename", "j k": "vim::NormalBefore"})
        (backup,) = self.backups.iterdir()
        self.assertEqual((backup / "settings.json").read_bytes(), original)
        self.assertEqual(
            (backup / "created.txt").read_text(), "themes/rex-charcoal-atelier.json\n"
        )

    def test_invalid_input_stops_before_writing(self):
        self.config.mkdir(parents=True)
        self.keys.write_text("[broken")
        self.invoke("--apply", success=False)
        self.assertFalse(self.settings.exists())
        self.assertFalse(self.backups.exists())
        self.keys.write_text("[]")
        self.settings.write_text('{"a":1,"a":2}')
        self.invoke("--apply", success=False)
        self.assertFalse(self.backups.exists())

    def test_symlink_is_not_replaced(self):
        self.config.mkdir(parents=True)
        self.settings.symlink_to(self.home / "other.json")
        self.invoke("--apply", success=False)
        self.assertTrue(self.settings.is_symlink())
        self.assertFalse(self.keys.exists())


if __name__ == "__main__":
    unittest.main()
