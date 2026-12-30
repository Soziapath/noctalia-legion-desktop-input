import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from legion_input_widget import Backend, Widget, WidgetError, config_field, merge, state, widget_paths


class WidgetTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        environment = patch.dict(os.environ, {"HOME": str(self.root)}, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        self.widget = Widget()
        self.backend = Backend(
            program="legion-desktop-input", config=self.root / "daemon" / "config.json",
            fallback=None, manager_available=True, known_inputplumber=True, runtime=None,
        )
        self.backend.defaults = {"deadzone": 0.18, "layers": {"desktop": {"buttons": {"b": {"key": 1}}}}}
        self.backend.capabilities = {"backend": "inputplumber", "perStick": True, "liveReload": True, "telemetry": True}
        self.widget.daemon = self.backend
        self.validate = patch.object(self.backend, "validate").start()
        self.activate = patch.object(self.backend, "activate").start()
        self.addCleanup(patch.stopall)

    def test_layout_default_and_overrides(self):
        paths = widget_paths()
        self.assertEqual(paths["data"], self.root / ".local/share/noctalia-legion-desktop-input")
        self.assertEqual(paths["config"], self.root / ".config/noctalia-legion-desktop-input")
        self.assertEqual(paths["state"], self.root / ".local/state/noctalia-legion-desktop-input")
        self.assertEqual(paths["cache"], self.root / ".cache/noctalia-legion-desktop-input")
        self.assertIsNone(paths["runtime"])
        os.environ["XDG_DATA_HOME"] = str(self.root / "xdg")
        os.environ["XDG_RUNTIME_DIR"] = str(self.root / "live")
        self.assertEqual(widget_paths()["runtime"], self.root / "live/noctalia-legion-desktop-input")
        self.assertEqual(widget_paths()["data"], self.root / "xdg/noctalia-legion-desktop-input")
        os.environ["PROJECT_DATA_HOME"] = str(self.root / "shared data")
        self.assertEqual(widget_paths()["data"], self.root / "shared data/noctalia-legion-desktop-input")
        os.environ["APP_DATA_DIR"] = str(self.root / "instance")
        self.assertEqual(widget_paths()["data"], self.root / "instance")
        os.environ["APP_DATA_DIR"] = "relative"
        with self.assertRaisesRegex(WidgetError, "absolute"):
            widget_paths()

    def test_merge_binding_types_null_and_empty_lists(self):
        default = {"key": 1}
        self.assertEqual(merge(default, {"action": {"CloseWindow": {"id": None}}}),
                         {"action": {"CloseWindow": {"id": None}}})
        self.assertEqual(merge({"relative": 0, "sensitivity": 14}, {"negative": {"key": 1}}),
                         {"negative": {"key": 1}})
        self.assertEqual(merge({"negative": {"key": 1}, "threshold": 0.1}, {"relative": 0, "sensitivity": 14}),
                         {"relative": 0, "sensitivity": 14})
        self.assertEqual(merge({"combos": [{}]}, {"combos": []}), {"combos": []})
        self.assertEqual(merge({"deadzone": 0.18}, {"future": {"opt": None}}),
                         {"deadzone": 0.18, "future": {"opt": None}})
        self.assertEqual(config_field({"configText": '{"combos":[],"action":{"id":null}}'}),
                         {"combos": [], "action": {"id": None}})

    def test_profile_operations_round_trip(self):
        cli = self.widget.profile_command
        config = {"layers": {"desktop": {"combos": []}, "workspace": {"buttons": {
            "b": {"action": {"CloseWindow": {"id": None}}}
        }}}}
        cli("profile-create", {"name": "First", "configText": json.dumps(config)})
        cli("profile-duplicate", {"name": "First", "newName": "Second"})
        path = self.root / "profile export.json"
        cli("profile-export", {"name": "Second", "path": path.as_uri()})
        self.assertEqual(json.loads(path.read_bytes()), config)
        with self.assertRaisesRegex(WidgetError, "already exists"):
            cli("profile-export", {"name": "Second", "path": path.as_uri()})
        cli("profile-import", {"name": "Imported", "path": path.as_uri()})
        self.assertEqual(json.loads(cli("profile-load", {"name": "Imported"})["configText"]), config)
        cli("profile-reset", {"name": "Second"})
        self.assertEqual(cli("profile-load", {"name": "Second"})["config"], {})
        self.assertEqual(cli("profile-delete", {"name": "Second"})["profiles"], ["First", "Imported"])
        with self.assertRaisesRegex(WidgetError, "already exists"):
            cli("profile-create", {"name": "First"})

    def test_apply_sets_profile_after_backend_acceptance(self):
        self.widget.profile_command("profile-create", {"name": "Work"})
        result = self.widget.apply({"configText": '{"deadzone":0.2}', "profile": "Work", "expectedConfigText": "{}"})
        self.assertEqual(result["activeProfile"], "Work")
        self.assertEqual(self.widget.profile_command("profile-load", {"name": "Work"})["config"], {"deadzone": 0.2})
        self.assertEqual(json.loads(self.backend.config.read_bytes()), {"deadzone": 0.2})
        self.assertEqual(self.backend.config.stat().st_mode & 0o777, 0o600)
        self.activate.assert_called_once()

    def test_candidate_rejection_leaves_target_and_profile_unchanged(self):
        self.widget.profile_command("profile-create", {"name": "Work"})
        self.validate.side_effect = WidgetError("invalid candidate")
        with self.assertRaisesRegex(WidgetError, "invalid candidate"):
            self.widget.apply({"config": {"bad": 1}, "profile": "Work"})
        self.assertFalse(self.backend.config.exists())
        self.activate.assert_not_called()
        self.assertEqual(self.widget.profiles()["profiles"]["Work"], {})

    def test_restart_failure_restores_old_bytes(self):
        previous = b'{ "deadzone": .3 }'.replace(b".3", b"0.3")
        self.backend.config.parent.mkdir()
        self.backend.config.write_bytes(previous)
        self.activate.side_effect = [WidgetError("activation failed"), None]
        with self.assertRaisesRegex(WidgetError, "previous configuration was restored"):
            self.widget.apply({"config": {"deadzone": 0.2}})
        self.assertEqual(self.backend.config.read_bytes(), previous)
        self.assertEqual(self.activate.call_count, 2)

    def test_failed_activation_restores_absence_with_inherited_fallback(self):
        fallback = self.root / "fallback.json"
        fallback.write_text('{"deadzone":0.22}')
        self.backend.fallback = fallback
        self.assertEqual(self.widget.load()["configSource"], str(fallback))
        self.activate.side_effect = [WidgetError("activation failed"), None]
        with self.assertRaisesRegex(WidgetError, "previous configuration was restored"):
            self.widget.apply({"config": {"deadzone": 0.2}, "expectedConfig": {"deadzone": 0.22}})
        self.assertFalse(self.backend.config.exists())
        self.assertEqual(self.widget.load()["config"], {"deadzone": 0.22})

    def test_apply_rejects_stale_ui_and_concurrent_external_edit(self):
        self.backend.config.parent.mkdir()
        self.backend.config.write_text('{"deadzone":0.3}')
        with self.assertRaisesRegex(WidgetError, "since it was opened"):
            self.widget.apply({"config": {}, "expectedConfig": {}})

        def external_edit(_):
            self.backend.config.write_text('{"deadzone":0.4}')

        self.validate.side_effect = external_edit
        with self.assertRaisesRegex(WidgetError, "during validation"):
            self.widget.apply({"config": {}})
        self.activate.assert_not_called()
        self.assertEqual(self.widget.load()["config"], {"deadzone": 0.4})

    def test_nix_store_target_is_read_only_even_via_symlink(self):
        self.backend.config.parent.mkdir()
        self.backend.config.symlink_to("/nix/store/immutable-adapter-config")
        self.assertIn("immutable", self.backend.apply_problem)
        with self.assertRaisesRegex(WidgetError, "immutable"):
            self.widget.apply({"config": {}})
        self.validate.assert_not_called()
        self.activate.assert_not_called()

    def test_state_only_uses_current_versioned_sample(self):
        os.environ["XDG_RUNTIME_DIR"] = str(self.root)
        runtime = self.root / "legion-desktop-input"
        runtime.mkdir()
        (runtime / "layer").write_text("window")
        self.assertEqual(state(), {"layer": "window", "telemetry": None})
        sample = {"version": 1, "layer": "workspace", "axes": [0.2, 0.4, 0, 0]}
        telemetry = runtime / "telemetry.json"
        telemetry.write_text(json.dumps(sample))
        self.assertEqual(state(), {"layer": "workspace", "telemetry": sample})
        os.utime(telemetry, (1, 1))
        self.assertEqual(state(), {"layer": "window", "telemetry": None})


if __name__ == "__main__":
    unittest.main()
