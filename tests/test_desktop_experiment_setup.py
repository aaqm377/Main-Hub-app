"""Exercise the desktop adapter against an independent workspace."""

import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from functions.main_hub.integrated_setup import CONTROL_OPTIONS, REFERENCE_OPTIONS, SELECTION_OPTIONS
from processing_engine import ProcessingSession
from setup_engine import SetupSession


class DesktopExperimentSetupTests(unittest.TestCase):
    def setUp(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.workspace = Path(scratch.name).resolve()
        self.root = self.workspace / "experiment_data"
        functions = Path(os.environ["MAIN_HUB_EXPERIMENTS"]) / "functions"
        (self.workspace / "functions").symlink_to(functions, target_is_directory=True)
        self.session = SetupSession(self.workspace)

    def setup(self, action, **values):
        return self.session.handle({"action": action, **values})

    def create_draft(self):
        draft = self.setup("start", mode="new", date="261120", family="native_smoke",
                           plateFormat=12, plateCount=1, plateType="Exposure")
        config = self.setup("build_yaml", modules=self.setup("catalog")["defaultModules"])
        return draft["name"], config["yaml"]

    def test_plate_well_dropdown_choices_follow_shared_setup_options(self):
        self.assertEqual(self.setup("catalog")["layoutChoices"], {
            "selection": SELECTION_OPTIONS,
            "control": CONTROL_OPTIONS,
            "reference": REFERENCE_OPTIONS,
        })
        self.create_draft()
        choices = {"selection": "kan/amp", "control": "positive", "reference": "ref"}
        self.setup("edit_wells", wells=["A1", "A2"], values=choices)
        returned = self.setup("select_wells", wells=["A1", "A2"])["wellValues"]
        self.assertEqual({field: returned[field] for field in choices}, choices)

    def test_plate_clipboard_edit_and_rename_keep_canonical_run_data(self):
        name, yaml = self.create_draft()
        for well, replicate in (("A1", "3"), ("A2", "4")):
            self.setup("edit_wells", wells=[well], values={"replicate": replicate})
        self.setup("copy", wells=["A1", "A2"])
        self.assertEqual(self.setup("add_plate", plateType="Readout")["selectedPlate"], 2)
        self.setup("paste", plate=2, wells=["B1"])
        with self.assertRaises(ValueError):
            self.setup("paste", plate=2, wells=["B4"])
        self.assertEqual(self.setup("remove_plate", plate=1)["plates"][0]["kind"], "Readout")
        self.assertEqual(self.setup("select_wells", wells=["B1"])["wellValues"]["replicate"], "3")
        self.assertEqual(self.setup("select_wells", wells=["B2"])["wellValues"]["replicate"], "4")

        rows = [{"Condition": "Desktop reference"}]
        preview = self.setup("preview", yaml=yaml, conditionRows=rows)
        self.assertEqual(len(preview["sheets"][0]["rows"]), len(preview["sheets"][0]["fills"]))
        with self.assertRaises(ValueError):
            self.setup("save", token=preview["token"], confirmed=False)
        path = Path(self.setup("save", token=preview["token"], confirmed=True)["saved"])
        acquisition = path / "raw_data" / "acquisition.xlsx"
        acquisition.write_bytes(b"preserved acquisition")
        edit = self.setup("start", mode="edit", source=name, plateCount=1)
        self.assertIn("Desktop reference", [row["Condition"] for row in edit["conditionRows"]])
        self.setup("edit_wells", wells=["B1"], values={"replicate": "2"})
        edited_preview = self.setup("preview", yaml=edit["yaml"], conditionRows=edit["conditionRows"])
        with self.assertRaises(ValueError):
            self.setup("save", token=edited_preview["token"], confirmed=True, overwriteName="wrong")
        self.setup("save", token=edited_preview["token"], confirmed=True, overwriteName=name)
        self.assertTrue(list((path / "setup_backups").iterdir()))

        new_name = "261121_native_smoke_r1"
        rename = self.setup("rename_preview", name=new_name)
        self.assertTrue(rename["changes"])
        updated = self.setup("rename", token=rename["token"], confirmed=True, overwriteName=name)
        self.assertEqual(updated["name"], new_name)
        self.assertTrue(path.is_symlink())
        renamed = self.root / new_name
        self.assertIn("Desktop reference", (renamed / f"{new_name}.md").read_text())
        self.assertEqual((renamed / "raw_data" / acquisition.name).read_bytes(), b"preserved acquisition")

    def test_standalone_yaml_and_processing_preflight(self):
        name, yaml = self.create_draft()
        preview = self.setup("preview", yaml=yaml)
        path = Path(self.setup("save", token=preview["token"], confirmed=True)["saved"])
        config_path = path / "master_config.yaml"
        original = self.setup("open_config", source=name)["yaml"]
        updated = original + "\n# A reviewed change\n"
        review = self.setup("review_config", source=name, yaml=updated)

        config_path.write_text(original + "\n# An external change\n")
        with self.assertRaisesRegex(ValueError, "changed on disk"):
            self.setup("save_config", source=name, token=review["token"], confirmed=True)
        previous = self.setup("open_config", source=name)["yaml"]
        review = self.setup("review_config", source=name, yaml=updated)
        self.setup("save_config", source=name, token=review["token"], confirmed=True)
        self.assertEqual(config_path.read_text(), updated)
        self.assertEqual((path / "master_config.before-main-hub.yaml").read_text(), previous)

        processor = ProcessingSession(self.workspace)
        request = {"run": name, "mode": "selected", "stage": "data_import"}
        with patch("processing_engine.matching_source_files", return_value=()):
            blocked = processor.handle({"action": "plan", **request})
            self.assertEqual(blocked["readiness"][0]["state"], "Blocked")
            self.assertIsNone(blocked["token"])
            raw = path / "raw_data"
            (raw / "scan_OD600.xlsx").touch()
            (raw / "scan_second.xlsx").touch()
            inputs = processor.handle({"action": "inputs", "run": name})
            sources = {"primary": inputs["primary"], "secondary": inputs["secondary"]}
            ready = processor.handle({"action": "plan", **request, **sources})
        self.assertTrue(ready["token"])
        self.assertEqual(ready["stages"], ("data_import",))
