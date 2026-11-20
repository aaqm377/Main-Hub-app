"""Native setup draft commands using Main Hub's workbook and YAML services."""

from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import uuid4

from functions.main_hub.condition_planning import CONDITION_PLAN_COLUMNS
from functions.main_hub.config_builder import (
    build_master_config_preview, discover_config_modules, parse_master_config_draft,
)
from functions.main_hub.controller import discover_runs
from functions.main_hub.integrated_setup import (
    LAYOUT_FIELDS, apply_well_values, build_plate_setup_preview,
    plate_widget_cells, propose_setup, save_integrated_setup,
)
from functions.main_hub.setup_session import initialize_setup


class SetupSession:
    def __init__(self, workspace: Path):
        self.workspace = workspace
        self.root = (workspace / "experiment_data").resolve()
        self.draft = None
        self.review = None

    def handle(self, request):
        action = request["action"]
        if action == "catalog":
            runs = discover_runs(self.root)
            modules = discover_config_modules(self.workspace / "functions")
            return {"sources": [r.name for r in runs if r.path.resolve().parent == self.root
                                and (r.path / "gen_template_info.yaml").is_file()],
                    "modules": [{"id": m.key, "label": m.label, "stage": m.step} for m in modules],
                    "layoutFields": LAYOUT_FIELDS, "conditionColumns": CONDITION_PLAN_COLUMNS}

        if action == "start":
            runs = [r for r in discover_runs(self.root) if r.path.resolve().parent == self.root]
            source = next((r for r in runs if r.name == request.get("source")), None)
            count = request["plateCount"]
            if not 1 <= count <= 24:
                raise ValueError("Enter a plate count from 1 through 24.")
            proposal = propose_setup(mode=request["mode"], run_date=request["date"],
                                     family=request.get("family", ""), existing_runs=runs, source_run=source)
            result = initialize_setup(mode=request["mode"], edit_source=None, proposal=proposal,
                                      plate_format=request["plateFormat"], plate_count=count,
                                      default_plate_type=request["plateType"])
            self.draft = result.draft
            self.review = None
            yaml_text = ""
            if source is not None and request["mode"] == "clone":
                with TemporaryDirectory() as tmp:
                    preview = build_plate_setup_preview(self.draft, preview_root=tmp)
                    yaml_text = (preview.workbook_path.parent / "master_config.yaml").read_text()
            return {**self.layout(), "conditionRows": result.condition_plan_rows, "yaml": yaml_text}

        if self.draft is None:
            raise ValueError("Create a setup draft first.")
        if action == "edit_wells":
            targets = [(request["plate"], well) for well in request["wells"]]
            self.draft = apply_well_values(self.draft, targets, request["values"])
            self.review = None
            return self.layout()
        if action == "build_yaml":
            modules = {m.key: m for m in discover_config_modules(self.workspace / "functions")}
            chosen = request["modules"]
            preview = build_master_config_preview(
                self.root / self.draft.experiment_name, data_import=modules[chosen["data_import"]],
                df_transform=modules[chosen["df_transform"]], plotting=modules[chosen["plotting"]],
                data_analysis=[modules[key] for key in request.get("analysis", [])],
                plate_format=self.draft.plate_format,
            )
            self.check_config(preview)
            self.review = None
            return {"yaml": preview.yaml_text}
        if action == "preview":
            self.review = None
            yaml_text = request["yaml"]
            config = parse_master_config_draft(yaml_text,
                expected_data_file=f"{self.draft.experiment_name}.xlsx")
            self.check_config(config)
            with TemporaryDirectory() as tmp:
                preview = build_plate_setup_preview(self.draft, preview_root=tmp)
                sheets = [{"name": sheet.name, "rows": [
                    [str(value) if value is not None else "" for value in row.values()]
                    for row in sheet.rows]} for sheet in preview.sheets]
            token = uuid4().hex
            self.review = (token, self.draft.fingerprint, yaml_text, request.get("conditionRows", []))
            return {"token": token, "sheets": sheets}
        if action == "save":
            if not self.review or (request["token"], self.draft.fingerprint) != self.review[:2]:
                raise ValueError("Review a current workbook preview before saving.")
            _, _, yaml_text, rows = self.review
            saved = save_integrated_setup(self.draft, experiment_root=self.root,
                                           master_config_text=yaml_text, condition_plan_rows=rows)
            self.review = None
            return {"saved": str(saved.run_path)}
        raise ValueError(f"Unknown setup action: {action}")

    @staticmethod
    def check_config(preview):
        if not preview.valid:
            raise ValueError("\n".join(f"{issue.path}: {issue.message}" for issue in preview.issues
                                       if issue.severity == "error"))

    def layout(self):
        draft = self.draft
        return {"name": draft.experiment_name, "plates": [
            {"number": number, "kind": kind, "cells": plate_widget_cells(draft, number)}
            for number, kind in enumerate(draft.plate_types, 1)
        ]}
