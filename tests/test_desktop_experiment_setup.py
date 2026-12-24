"""Exercise the desktop adapter against an independent workspace."""

import os
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from condition_usage import ConditionUsage
from functions.main_hub.integrated_setup import CONTROL_OPTIONS, REFERENCE_OPTIONS, SELECTION_OPTIONS
from library_engine import LibrarySession
from processing_engine import ProcessingSession
from record_engine import RecordSession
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
        self.session.strains.library = LibrarySession(self.workspace, maps=lambda: ())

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

    def test_mg1655_wt_preset_clears_parameters_and_retains_replicates(self):
        self.create_draft()
        self.setup("edit_wells", wells=["A1"], values={
            "reporter": "Previous reporter", "replicate": "2",
            "parameter_1": "IPTG", "parameter_1_value": "0", "parameter_1_units": "µM",
            "parameter_2": "660nm Light", "parameter_2_value": "0", "parameter_2_units": "%",
        })
        self.setup("edit_wells", wells=["A2"], values={"replicate": "3"})
        self.setup("edit_wells", wells=["A1", "A2"], preset="mg1655_wt")
        for well, replicate in (("A1", "2"), ("A2", "3")):
            self.assertEqual(self.setup("select_wells", wells=[well])["wellValues"], {
                "condition": "MG1655 WT", "reporter": "", "selection": "none",
                "parameter_1": "", "parameter_1_value": "", "parameter_1_units": "",
                "parameter_2": "", "parameter_2_value": "", "parameter_2_units": "",
                "control": "negative", "reference": "fold", "replicate": replicate,
            })

    def test_plate_layout_host_is_saved_before_a_strain_is_matched(self):
        name, yaml = self.create_draft()
        self.setup("edit_wells", wells=["A1", "A2"], values={"condition": "Treatment", "reporter": "Reporter"})
        self.setup("edit_wells", wells=["A2"], values={"parameter_1_value": "100"})
        self.setup("edit_wells", wells=["A3"], preset="mg1655_wt")
        self.setup("edit_wells", wells=["B1"], values={"condition": "Host only"})
        result = self.setup("edit_wells", wells=["B2"], values={"condition": "Unset"})
        keys = {group["condition"]: group["id"] for group in result["strainGroups"]}
        library = self.session.strains.library
        for code, host in (("sAQM001", "Custom Host"), ("sAQM002", "mg1655")):
            library.handle({
                "action": "create_table", "kind": "strain",
                "revision": library.handle({"action": "catalog"})["revision"],
                "fields": {"Strain Code": code, "Host Strain": host, "Plasmid(s)": "none"},
            })
        hosts = self.setup("strain_catalog")["strainHosts"]
        self.assertIn("Custom Host", hosts)
        self.assertIn("NEB Stable", hosts)
        self.assertEqual([host for host in hosts if host.casefold() == "mg1655"], ["MG1655"])
        choices = {keys["Treatment"]: {"host": "Custom Host"}, keys["Host only"]: {"host": "DH10B", "noStrain": True}}
        review = self.setup("preview", yaml=yaml, strainSelections=choices)
        path = Path(self.setup("save", token=review["token"], confirmed=True)["saved"])
        records = RecordSession(self.workspace)
        usage = ConditionUsage(records, library)
        self.assertEqual([(row["condition"]["condition"], row.get("host"), row["status"])
                          for row in usage.conditions(path)["rows"]], [
            ("Treatment", "Custom Host", "needsReview"), ("Treatment", "Custom Host", "needsReview"),
            ("MG1655 WT", "MG1655", "needsReview"), ("Host only", "DH10B", "noStrain"),
            ("Unset", None, "needsReview"),
        ])
        edit = self.setup("start", mode="edit", source=name, plateCount=1)
        self.assertEqual(edit["strainSelections"][keys["Treatment"]], {"host": "Custom Host"})
        self.assertEqual(edit["strainSelections"][keys["Host only"]], choices[keys["Host only"]])

    def test_verify_strains_and_open_saved_plate_associations(self):
        name, yaml = self.create_draft()
        self.setup("edit_wells", wells=["A1", "A2", "B3"], values={
            "condition": "Example", "reporter": "Reporter", "parameter_1": "Light", "parameter_1_units": "%",
            "parameter_1_value": "0",
        })
        self.setup("edit_wells", wells=["A2"], values={"parameter_1_value": "100"})
        self.setup("edit_wells", wells=["A3"], preset="blank")
        self.setup("edit_wells", wells=["B1"], values={"condition": "Unknown"})
        result = self.setup("edit_wells", wells=["B2"], preset="mg1655_wt")
        groups = {group["condition"]: group for group in result["strainGroups"]}
        example = groups["Example"]["id"]
        self.assertEqual(groups["Example"]["wells"], [{"plate": 1, "wells": ["A1", "A2", "B3"]}])
        for code, label in (("pAQM001E", "Condition Fixture"), ("pAQM002E", "Reporter Fixture")):
            added = self.setup("strain_add_plasmid", strainGroup=example, values={
                "Plasmid Code": code, "Plasmid Name": label,
            })
            self.assertEqual(added["createdLibraryID"], code)
        selection = {"host": " MG1655 ", "conditionPlasmids": ["pAQM001E"], "reporterPlasmids": ["pAQM002E"]}
        self.assertEqual(self.setup("strain_verify", strainGroup=example, strainSelection=selection)["strainMatches"], [])
        strain = self.setup("strain_create", strainGroup=example, strainSelection=selection)["createdLibraryID"]
        self.assertEqual(strain, "sAQM001U")

        library = self.session.strains.library
        for code, plasmids in (("sAQM001", "pAQM002E, pAQM001E"), ("sAQM002", "none")):
            with library.storage() as (_, revision, _):
                pass
            library.handle({"action": "create_table", "kind": "strain", "revision": revision, "fields": {
                "Strain Code": code, "Host Strain": "MG1655", "Plasmid(s)": plasmids, "Box": "1", "Position": "1",
            }})
        matches = self.setup("strain_verify", strainGroup=example, strainSelection=selection)["strainMatches"]
        self.assertEqual({match["id"]: match["location"] for match in matches},
                         {"sAQM001": "Box 1 · Position 1", "sAQM001U": "Unsaved strain"})
        wt = groups["MG1655 WT"]["id"]
        wt_selection = {"host": "mg1655", "conditionNone": True}
        self.assertEqual([match["id"] for match in self.setup("strain_verify", strainGroup=wt,
                         strainSelection=wt_selection)["strainMatches"]], ["sAQM002"])
        with self.assertRaisesRegex(ValueError, "no longer matches"):
            self.setup("preview", yaml=yaml, strainSelections={example: {**selection, "strainID": "sAQM002"}})

        planned = {example: {**selection, "strainID": strain},
                   wt: {**wt_selection, "strainID": "sAQM002"},
                   groups["Unknown"]["id"]: {"host": "Pending host"}}
        review = self.setup("preview", yaml=yaml, strainSelections=planned)
        path = Path(self.setup("save", token=review["token"], confirmed=True)["saved"])
        records = RecordSession(self.workspace)
        links = records.strain_associations(path)["groups"]
        self.assertEqual([link["status"] for link in links].count("noStrain"), 1)
        self.assertEqual([link.get("strainID") for link in links].count(strain), 2)
        self.assertTrue(any(link["status"] == "needsReview" for link in links))

        usage = ConditionUsage(records, library)
        conditions = usage.conditions(path)
        self.assertIsNone(conditions["warning"])
        self.assertEqual(len(conditions["rows"]), 4)
        experiments = usage.experiments(strain, [path])
        self.assertEqual(experiments["warnings"], [])
        run, = experiments["runs"]
        self.assertEqual(run["id"], name)
        self.assertEqual([row["condition"]["parameter_1_value"] for row in run["rows"]], ["0", "100"])
        condition, = [row for row in conditions["rows"] if row["id"] == run["rows"][0]["id"]]
        self.assertEqual(condition["wells"][0]["wells"], ["A1", "B3"])
        self.assertEqual(condition["strain"]["code"], strain)
        self.assertEqual([(item["name"], item["roles"]) for item in condition["plasmids"]],
                         [("(pAQM001E) Condition Fixture", ["condition"]),
                          ("(pAQM002E) Reporter Fixture", ["reporter"])])

        edit = self.setup("start", mode="edit", source=name, plateCount=1)
        self.assertEqual(edit["strainSelections"], planned)
        rename = self.setup("rename_preview", name="261121_native_smoke_r1")
        renamed = self.setup("rename", token=rename["token"], confirmed=True, overwriteName=name)
        self.assertEqual(renamed["strainSelections"], planned)
        renamed_path = self.root / renamed["name"]
        self.assertEqual(records.strain_associations(renamed_path)["groups"], links)
        (renamed_path / "plate_layout.csv").write_bytes((renamed_path / "plate_layout.csv").read_bytes() + b"\n")
        stale = usage.conditions(renamed_path)
        self.assertIn("Plate Setup changed", stale["warning"])
        self.assertEqual([row["status"] for row in stale["rows"]], ["needsReview"] * 4)
        self.assertEqual(stale["rows"][0]["wells"][0]["wells"], ["A1", "B3"])
        experiments = usage.experiments(strain, [renamed_path, path])
        self.assertEqual(experiments["runs"], [])
        self.assertEqual(len(experiments["warnings"]), 1)

        (renamed_path / "strain_associations.json").unlink()
        unreviewed = usage.conditions(renamed_path)
        self.assertEqual(unreviewed["rows"], stale["rows"])
        self.assertIsNone(unreviewed["warning"])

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

    def test_match_condition_then_edit_and_clone_historical_run(self):
        name, yaml = self.create_draft()
        self.setup("edit_wells", wells=["A1", "A2", "A3"], values={
            "condition": "Host control", "parameter_1": "Light", "parameter_1_value": "0",
            "parameter_1_units": "%",
        })
        self.setup("edit_wells", wells=["A2", "A3"], values={"parameter_1_value": "100"})
        library = self.session.strains.library
        library.handle({
            "action": "create_table", "kind": "strain", "revision": library.handle({"action": "catalog"})["revision"],
            "fields": {"Strain Code": "sAQM001", "Host Strain": "MG1655", "Plasmid(s)": "none"},
        })
        preview = self.setup("preview", yaml=yaml)
        path = Path(self.setup("save", token=preview["token"], confirmed=True)["saved"])
        record = RecordSession(self.workspace)
        document = record.strain_associations(path)
        document.pop("setupAssignments")
        original, pending = document["groups"]
        original.update(status="linked", strainID="sAQM001", evidence="Historical review")
        (path / "strain_associations.json").write_text(json.dumps(document))
        plate = (path / "plate_setup.xlsx").read_bytes()
        usage = ConditionUsage(record, library)

        # A setup edit loaded before the Record Hub save must reload the changed associations.
        editing = self.setup("start", mode="edit", source=name, plateCount=1)
        self.assertEqual(editing["strainGroups"][0]["previousStrains"], ["sAQM001"])
        self.assertEqual(editing["strainSelections"], {})
        reviewed = usage.conditions(path)
        _, row = reviewed["rows"]
        request = {"revision": reviewed["reviewRevision"], "conditionID": row["id"]}
        match = {"host": "MG1655", "conditionNone": True}
        candidates = usage.match_condition(path, {**request, "strainSetup": {
            "action": "strain_verify", "strainSelection": match,
        }})
        self.assertEqual([item["id"] for item in candidates["strainMatches"]], ["sAQM001"])
        commit = {**request, "strainSetup": {"action": "strain_save",
                                             "strainSelection": {**match, "strainID": "sAQM001"}}}
        usage.match_condition(path, commit)
        with self.assertRaisesRegex(ValueError, "saved conditions changed"):
            usage.match_condition(path, commit)
        reviewed = record.strain_associations(path)
        self.assertEqual(reviewed["groups"][0], original)
        self.assertEqual(reviewed["groups"][1]["id"], pending["id"])
        self.assertEqual(reviewed["groups"][1]["status"], "linked")
        self.assertEqual((path / "plate_setup.xlsx").read_bytes(), plate)

        preview = self.setup("preview", yaml=editing["yaml"])
        with self.assertRaisesRegex(ValueError, "Reload the run"):
            self.setup("save", token=preview["token"], confirmed=True, overwriteName=name)
        editing = self.setup("start", mode="edit", source=name, plateCount=1)
        self.setup("edit_wells", wells=["A3"], values={"parameter_1_value": "50"})
        preview = self.setup("preview", yaml=editing["yaml"])
        self.setup("save", token=preview["token"], confirmed=True, overwriteName=name)
        groups = record.strain_associations(path)["groups"]
        self.assertEqual(groups[0], original)
        self.assertEqual(groups[1]["wells"][0]["wells"], ["A2"])
        self.assertEqual(groups[2]["status"], "needsReview")

        clone = self.setup("start", mode="clone", source=name, date="261122", family="",
                           plateFormat=12, plateCount=1, plateType="Exposure")
        self.assertEqual(clone["strainGroups"][0]["previousStrains"], ["sAQM001"])
        preview = self.setup("preview", yaml=clone["yaml"], strainSelections=clone["strainSelections"])
        cloned_path = Path(self.setup("save", token=preview["token"], confirmed=True)["saved"])
        clones = record.strain_associations(cloned_path)["groups"]
        self.assertEqual([group["status"] for group in clones], ["linked", "linked", "needsReview"])
        self.assertIn(name, clones[0]["evidence"])
        self.assertEqual(record.strain_associations(path)["groups"], groups)

    def test_choose_library_strain_without_entering_plasmid_roles(self):
        _, yaml = self.create_draft()
        configured = self.setup("edit_wells", wells=["A1"], values={"condition": "Example", "reporter": "Reporter"})
        self.setup("edit_wells", wells=["A2"], values={"condition": "Another condition"})
        key = configured["strainGroups"][0]["id"]
        self.setup("strain_add_plasmid", strainGroup=key,
                   values={"Plasmid Code": "pAQM001E", "Plasmid Name": "Fixture Plasmid"})
        library = self.session.strains.library
        library.handle({"action": "create_table", "kind": "strain", "revision": library.handle({"action": "catalog"})["revision"],
                        "fields": {"Strain Code": "sAQM001", "Host Strain": "MG1655", "Plasmid(s)": "pAQM001E",
                                   "Box": "1", "Position": "8", "Notes": "Special control"}})
        candidate, = self.setup("strain_directory", strainGroup=key)["strainDirectory"]
        self.assertEqual((candidate["id"], candidate["host"], candidate["location"]),
                         ("sAQM001", "MG1655", "Box 1 · Position 8"))
        self.assertIn("(pAQM001E) Fixture Plasmid", candidate["plasmids"])
        self.assertIn("Special control", candidate["search"])

        with self.assertRaisesRegex(ValueError, "Enter the host strain"):
            self.setup("preview", yaml=yaml, strainSelections={key: {"strainID": candidate["id"]}})
        with self.assertRaisesRegex(ValueError, "no longer in the Library"):
            self.setup("preview", yaml=yaml, strainSelections={key: {"strainID": "sAQM999", "direct": True}})
        selected = {"strainID": candidate["id"], "direct": True}
        review = self.setup("preview", yaml=yaml, strainSelections={key: selected})
        path = Path(self.setup("save", token=review["token"], confirmed=True)["saved"])
        usage = ConditionUsage(RecordSession(self.workspace), library)
        results = usage.conditions(path)
        linked, pending = results["rows"]
        self.assertEqual(linked["strain"]["code"], candidate["id"])
        self.assertEqual(linked["plasmids"], [{"id": "paqm001e", "name": "(pAQM001E) Fixture Plasmid",
                                             "roles": [], "available": True}])
        usage.match_condition(path, {"revision": results["reviewRevision"], "conditionID": pending["id"],
                                     "strainSetup": {"action": "strain_save", "strainSelection": selected}})
        reviewed = usage.conditions(path)["rows"]
        self.assertEqual([group["strain"]["code"] for group in reviewed], [candidate["id"]] * 2)
        self.assertEqual([group["plasmids"] for group in reviewed], [linked["plasmids"]] * 2)

    def test_flow_setup_and_preflight(self):
        options = dict(histograms=True, violins=False, include_ratio=False)
        draft = self.setup("start", mode="new", date="261224", family="flow_check",
                           plateFormat=24, plateCount=1, plateType="Readout",
                           flow=True, flowOptions=options)
        self.assertEqual(draft["flowOptions"], options)
        self.assertIn("plate_format: 24", draft["yaml"])
        self.assertIn("module_type: extract_flow", draft["yaml"])
        self.setup("edit_wells", wells=["A1"], values={"condition": "HM071"})
        review = self.setup("preview", yaml=draft["yaml"])
        run = Path(self.setup("save", token=review["token"], confirmed=True)["saved"])
        inputs = ProcessingSession(self.workspace)
        self.assertEqual(inputs.handle(dict(action="inputs", run=run.name))["flowCount"], 0)
        (run / "raw_data" / "sample-1.fcs").touch()
        self.assertEqual(inputs.handle(dict(action="inputs", run=run.name))["flowCount"], 1)
        plan = inputs.handle(dict(action="plan", run=run.name, mode="recommended"))
        self.assertTrue(plan["token"], plan)
        self.assertIn("plotting", plan["stages"])
        self.assertEqual(self.setup("start", mode="edit", source=run.name, plateCount=1)["flowOptions"], options)
        clone = self.setup("start", mode="clone", source=run.name, date="261225",
                           plateFormat=24, plateCount=1, plateType="Readout")
        self.assertEqual(clone["flowOptions"], options)
        self.assertIn("data_file: .", clone["yaml"])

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
