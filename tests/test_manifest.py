import tomllib
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / "legion-desktop-input"


class ManifestTest(unittest.TestCase):
    def test_catalog_matches_manifest(self):
        manifest = tomllib.loads((PLUGIN / "plugin.toml").read_text())
        catalog = tomllib.loads((ROOT / "catalog.toml").read_text())
        self.assertEqual(len(catalog["plugin"]), 1)
        self.assertEqual(manifest["id"], f"soziapath/{PLUGIN.name}")
        for field in ("id", "name", "version", "plugin_api", "author", "license"):
            self.assertEqual(catalog["plugin"][0][field], manifest[field], field)

    def test_declared_entry_files_are_shipped(self):
        manifest = tomllib.loads((PLUGIN / "plugin.toml").read_text())
        self.assertTrue(any(widget["id"] == "controller" for widget in manifest["widget"]))
        self.assertTrue(any(panel["id"] == "settings" for panel in manifest["panel"]))
        for kind in ("service", "widget", "panel"):
            for entry in manifest.get(kind, []):
                file = (PLUGIN / entry["entry"]).resolve()
                self.assertEqual(file.suffix, ".luau")
                self.assertTrue(file.is_relative_to(PLUGIN))
                self.assertTrue(file.is_file(), file)
        self.assertTrue((PLUGIN / "legion_input_widget.py").is_file())
