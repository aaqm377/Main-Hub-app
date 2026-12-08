"""Native record requests exercise the same canonical files as Marimo."""

from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import yaml

from markdown_preview import render_markdown_preview
from record_engine import RecordSession
from functions.experiment_records.record_editor import RecordEditError
from functions.experiment_records.research_records import (
    CURATED_START_MARKER,
    plan_research_record,
    write_research_record,
)


class DesktopExperimentRecordTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        workspace = Path(temp.name).resolve()
        self.run = workspace / "experiment_data" / "261120_record_smoke_r1"
        self.run.mkdir(parents=True)
        (self.run / "plate_setup.xlsx").write_bytes(b"plate setup")
        write_research_record(plan_research_record(self.run))
        self.note = self.run / f"{self.run.name}.md"
        self.manifest = self.run / "evidence" / "manifest.yaml"
        self.session = RecordSession(workspace)

    def record(self, action, document=None, **values):
        if document is not None:
            values["revision"] = document["revision"]
        return self.session.handle(self.run, {"action": action, **values})

    def test_strain_associations_reject_stale_plate_layout_or_workbook(self):
        self.assertIsNone(self.record("strain_associations")["strainAssociations"])
        layout = self.run / "plate_layout.csv"
        setup = self.run / "plate_setup.xlsx"
        layout.write_text("normalized fixture")
        files = {layout: "plateLayoutSHA256", setup: "plateSetupSHA256"}
        data = {"schema": 1, "run": self.run.name,
                "groups": [{"id": "1", "status": "linked", "strainID": "sAQM001"}],
                **{key: sha256(path.read_bytes()).hexdigest() for path, key in files.items()}}
        (self.run / "strain_associations.json").write_text(json.dumps(data))
        self.assertEqual(self.record("strain_associations")["strainAssociations"], data)
        for path in files:
            with self.subTest(path=path.name):
                before = path.read_bytes()
                path.write_bytes(b"updated")
                with self.assertRaisesRegex(RecordEditError, "Plate Setup changed"):
                    self.record("strain_associations")
                path.write_bytes(before)

    def test_review_rejects_unconfirmed_and_stale_manifest_saves(self):
        original = self.note.read_text()
        document = self.record("load")["document"]
        changes = {"texts": {"Goal": "Native record smoke test."}}
        review = self.record("review", document, changes=changes)["review"]
        self.assertIn("+Native record smoke test.", review["diff"])
        self.assertEqual(self.note.read_text(), original)
        with self.assertRaisesRegex(RecordEditError, "Review and confirm"):
            self.record("save", document, token=review["token"], confirmed=False)
        self.manifest.write_text(self.manifest.read_text() + "\n# Updated outside the app\n")
        with self.assertRaisesRegex(RecordEditError, "changed on disk"):
            self.record("save", document, token=review["token"], confirmed=True)
        self.assertEqual(self.note.read_text(), original)
        document = self.record("load")["document"]
        review = self.record("review", document, changes=changes)["review"]
        saved = self.record("save", document, token=review["token"], confirmed=True)["document"]
        self.assertNotEqual(saved["revision"], document["revision"])
        self.assertIn("Native record smoke test.", self.note.read_text())
        with self.assertRaisesRegex(RecordEditError, "Review and confirm"):
            self.record("save", saved, token=review["token"], confirmed=True)

    def test_completion_moves_curated_runs_into_work_queue_and_removes_saved_gaps(self):
        workspace = self.run.parents[1]
        history = workspace / "docs/experiments/run-record-completion-260515-onward.md"
        history.parent.mkdir(parents=True)
        history.write_text(f"### {self.run.name}\n\n- [ ] Check the original objective.\n")
        mirror = self.run.with_name("261120_record_smoke_r1_companion")
        mirror.mkdir()
        _, metadata_text, body = self.note.read_text().split("---", 2)
        metadata = yaml.safe_load(metadata_text)
        metadata.update(note_role="mirror", local_run=mirror.name,
                        canonical_note=f"../{self.run.name}/{self.note.name}")
        (mirror / f"{mirror.name}.md").write_text("---\n" + yaml.safe_dump(metadata) + "---" + body)
        missing = self.run.with_name("261120_record_smoke_r2")
        missing.mkdir()
        paths = (mirror, self.run, missing)
        queued, unavailable = self.session.completion(paths)
        self.assertEqual(queued["status"], "needsFigures")
        self.assertEqual(queued["companions"], [mirror.name])
        self.assertEqual(queued["history"], ["Check the original objective."])
        self.assertEqual(unavailable["status"], "unavailable")

        svg = self.run / "results/svg/source.svg"
        svg.parent.mkdir(parents=True)
        svg.write_text('<svg xmlns="http://www.w3.org/2000/svg"><text>Fixture</text></svg>')
        document = self.record("load")["document"]
        document = self.record("curate", document, source=document["sources"][0]["id"],
                               caption="Reviewed fixture figure")["document"]
        review = self.record("review", document, changes={"texts": {"Goal": "Compare the two test cases."}})["review"]
        self.record("save", document, token=review["token"], confirmed=True)

        queued, _ = self.session.completion(paths)
        self.assertEqual(queued["status"], "needsInformation")
        self.assertEqual(queued["figures"], 1)
        self.assertNotIn("Goal", [gap["section"] for gap in queued["gaps"]])

    def test_completion_only_exposes_unconfirmed_groups_from_each_physical_run(self):
        companion = self.run.with_name("261120_record_smoke_r1_companion")
        companion.mkdir()
        _, metadata_text, body = self.note.read_text().split("---", 2)
        metadata = yaml.safe_load(metadata_text)
        metadata.update(note_role="mirror", local_run=companion.name,
                        canonical_note=f"../{self.run.name}/{self.note.name}")
        (companion / f"{companion.name}.md").write_text("---\n" + yaml.safe_dump(metadata) + "---" + body)
        paths = (companion, self.run)

        resolved_groups = [
            {"id": "linked", "status": "linked", "strainID": "sAQM002",
             "condition": {"condition": "Fixture A"}},
            {"id": "none", "status": "noStrain", "condition": {"condition": "Fixture B"}},
        ]
        unresolved_groups = [
            {"id": "pending", "status": "needsReview", "condition": {"condition": "Fixture C"}},
            {"id": "reporter", "status": "needsReview", "condition": {"reporter": "Fixture D"}},
            {"id": "blank", "status": "needsReview", "condition": {"condition": "Blank"}},
            {"id": "unlabeled", "status": "needsReview", "condition": {"selection": "none"}},
        ]
        for path in paths:
            layout = path / "plate_layout.csv"
            setup = path / "plate_setup.xlsx"
            layout.write_text(f"Layout for {path.name}")
            setup.write_bytes(f"Workbook for {path.name}".encode())
            (path / "strain_associations.json").write_text(json.dumps({
                "schema": 1, "run": path.name,
                "groups": resolved_groups + (unresolved_groups if path == companion else []),
                "plateLayoutSHA256": sha256(layout.read_bytes()).hexdigest(),
                "plateSetupSHA256": sha256(setup.read_bytes()).hexdigest(),
            }))

        record, = self.session.completion(paths)
        self.assertEqual(record["run"], self.run.name)
        self.assertEqual(record["status"], "needsFigures")
        self.assertEqual(record["pendingStrainRuns"], [companion.name])
        action = {"action": "pending_strain_associations"}
        self.assertEqual(self.session.handle(companion, action)["strainAssociations"]["groups"], unresolved_groups[:2])
        self.assertEqual(self.session.handle(self.run, action)["strainAssociations"]["groups"], [])

        manifest = companion / "strain_associations.json"
        document = json.loads(manifest.read_text())
        document["groups"] = [{**group, "status": "linked", "strainID": "sAQM001U"}
                              for group in resolved_groups + unresolved_groups[:2]]
        manifest.write_text(json.dumps(document))
        record, = self.session.completion(paths)
        self.assertEqual(record["pendingStrainRuns"], [])
        self.assertEqual(self.session.handle(companion, action)["strainAssociations"]["groups"], [])
        self.assertEqual(self.session.strain_associations(companion)["groups"], document["groups"])

    def test_curate_then_link_evidence_without_turning_figures_into_observations(self):
        svg = self.run / "results" / "svg" / "01_fixture.svg"
        svg.parent.mkdir(parents=True)
        svg.write_text('<svg xmlns="http://www.w3.org/2000/svg"><text>Fixture</text></svg>')
        document = self.record("load")["document"]
        curated = self.record("curate", document, source=document["sources"][0]["id"], caption="Fixture figure")
        document = curated["document"]
        figure = document["figures"][0]
        self.assertEqual(figure["id"], "F01")
        self.assertEqual(Path(figure["path"]).read_bytes(), svg.read_bytes())

        results = next(section["entries"] for section in document["sections"] if section["name"] == "Results")
        self.assertEqual([entry["id"] for entry in results], ["O01"])
        added = self.record("new_entry", document, section="Results", existingIDs=["O01"])["entry"]
        self.assertEqual("O02", added["id"])
        result = deepcopy(results[0])
        result["title"] = "Fixture observation"
        next(field for field in result["fields"] if field["name"] == "Source")["value"] = "F01"
        conclusion = next(section["entries"][0] for section in document["sections"] if section["name"] == "Conclusions")
        conclusion["evidence"] = {"details": "Qualitative comparison", "figureIDs": ["F01"]}
        changes = {"entries": {"Results": [result, added], "Conclusions": [conclusion]}}
        review = self.record("review", document, changes=changes)["review"]
        self.assertTrue(review["token"])
        self.assertIn("+### O01 — Fixture observation", review["diff"])
        saved = self.record("save", document, token=review["token"], confirmed=True)["document"]
        self.assertEqual(saved["figures"][0]["supports"], ("C01",))
        self.assertEqual(yaml.safe_load(self.manifest.read_text())["figures"][0]["supports"], ["C01"])
        self.assertIn("F01; Qualitative comparison", self.note.read_text())
        self.assertEqual(self.note.read_text().count(CURATED_START_MARKER), 1)

    def test_invalid_updates_do_not_produce_save_tokens(self):
        document = self.record("load")["document"]
        result = next(section["entries"][0] for section in document["sections"] if section["name"] == "Results")
        result["id"] = "F01"
        with self.assertRaisesRegex(RecordEditError, "Results entries must start with O"):
            self.record("review", document, changes={"entries": {"Results": [result]}})
        with self.assertRaisesRegex(RecordEditError, "not an editable narrative"):
            self.record("review", document, changes={"texts": {"Plate setup": "fixture"}})

    def test_markdown_preview_renders_drafts_and_figures_without_touching_review(self):
        svg = self.run / "results" / "svg" / "sample preview.svg"
        svg.parent.mkdir(parents=True)
        svg.write_text('<svg xmlns="http://www.w3.org/2000/svg"><text>Fixture</text></svg>')
        document = self.record("load")["document"]
        document = self.record("curate", document, source=document["sources"][0]["id"],
                               caption="Fixture figure")["document"]
        original = self.note.read_text()
        changes = {"texts": {"Goal": "**Bold goal**\n\n| Column |\n| --- |\n| Value |"}}
        review = self.record("review", document, changes=changes)["review"]
        draft_entry = next(section["entries"][0] for section in document["sections"] if section["name"] == "Results")
        draft_entry["id"] = ""
        draft_entry["title"] = "Unsaved observation"
        changes["entries"] = {"Results": [draft_entry]}
        draft = self.record("markdown_preview", document, changes=changes)
        html = render_markdown_preview(draft["markdown"], self.note, self.run.parents[1])
        self.assertIn("<strong>Bold goal</strong>", html)
        self.assertIn("<table>", html)
        self.assertIn("Unsaved observation</h3>", html)
        self.assertIn('src="data:image/svg+xml;base64,', html)
        self.assertNotIn("note_role:", html)
        self.assertEqual(self.note.read_text(), original)
        self.record("save", document, token=review["token"], confirmed=True)
        self.assertNotIn("Unsaved observation", self.note.read_text())

    def test_markdown_preview_keeps_links_and_limits_embedded_assets(self):
        local = self.run / "figure with space.svg"
        local.write_text('<svg xmlns="http://www.w3.org/2000/svg"></svg>')
        text = ("[Note](261120_record_smoke_r1.md)\n\n"
                "![Local](figure%20with%20space.svg) ![Remote](https://example.org/image.svg)\n\n"
                "<script>alert(1)</script>")
        html = render_markdown_preview(text, self.note, self.run.parents[1])
        self.assertIn(self.note.as_uri(), html)
        self.assertEqual(1, html.count('src="data:image/svg+xml;base64,'))
        self.assertNotIn('src="https:', html)
        self.assertNotIn("<script>", html)
