"""Native setup draft commands using Main Hub's workbook and YAML services."""

import yaml
from functions.pipeline_stages import is_flow
from contextlib import nullcontext
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from uuid import uuid4

from functions.main_hub.condition_planning import (
    CONDITION_PLAN_COLUMNS, condition_plan_csv, condition_plan_markdown,
    normalize_condition_plan,
)
from functions.main_hub.config_builder import (
    DEFAULT_SETUP_MODULE_TYPES, build_master_config_preview, discover_config_modules, modules_for_step,
    parse_master_config_draft, write_master_config,
)
from functions.main_hub.controller import (
    discover_runs, launch_template_designer,
)
from functions.main_hub.integrated_setup import (
    CONTROL_OPTIONS, LAYOUT_FIELDS, REFERENCE_OPTIONS, SELECTION_OPTIONS, build_plate_setup_preview,
    plate_widget_cells, prepare_well_editor_selection, propose_setup, save_integrated_setup,
)
from functions.main_hub.run_rename import plan_run_rename, rename_run
from functions.main_hub.setup_actions import (
    ApplyWellValuesAction, ChangePlateTypeAction, ClearWellValuesAction,
    perform_clipboard_action, perform_layout_action,
)
from functions.main_hub.setup_persistence import SETUP_FILES
from functions.main_hub.setup_session import (
    add_setup_plate, initialize_setup, prepare_setup_save, remove_selected_setup_plate,
)
from setup_strains import (
    ASSOCIATIONS_FILE, SetupStrains, association_lock, build_association_snapshot, groups_for, pair_id,
    store_associations, write_associations,
)


MG1655_WT_PRESET = {
    "condition": "MG1655 WT", "reporter": "", "selection": "none",
    "parameter_1": "", "parameter_1_value": "", "parameter_1_units": "",
    "parameter_2": "", "parameter_2_value": "", "parameter_2_units": "",
    "control": "negative", "reference": "fold",
}


class SetupSession:
    def __init__(self, workspace: Path):
        self.workspace = workspace
        self.root = (workspace / "experiment_data").resolve()
        self.draft = None
        self.review = None
        self.clipboard = None
        self.rename_preview = None
        self.original = None
        self.standalone_config = None
        self.strains = SetupStrains(workspace)
        self.association_snapshot = None
        self.initial_strain_selections = {}

    def handle(self, request):
        response = self._handle(request)
        if request["action"] in {"start", "rename", "open_config"} and response.get("yaml"):
            try:
                config = yaml.safe_load(response["yaml"])
            except yaml.YAMLError:
                return response  # Keep malformed saved YAML editable.
            if isinstance(config, dict) and is_flow(config):
                settings = (config.get("plotting") or {}).get("params") or {}
                response["flowOptions"] = {key: bool(settings.get(key, True))
                                           for key in ("histograms", "violins", "include_ratio")}
        return response

    def _handle(self, request):
        action = request["action"]
        if action == "catalog":
            runs = discover_runs(self.root)
            modules = discover_config_modules(self.workspace / "functions")
            default_modules = {}
            for step, preferred in DEFAULT_SETUP_MODULE_TYPES.items():
                options = modules_for_step(modules, step)
                if options:
                    default_modules[step] = next((m.key for m in options if m.module_type == preferred),
                                                 options[0].key)
            sources = [r for r in runs if r.path.resolve().parent == self.root
                       and (r.path / "gen_template_info.yaml").is_file()]
            return {"sources": [r.name for r in sources], "editSources": [r.name for r in sources if r.has_config],
                    "modules": [{"id": m.key, "label": m.label, "stage": m.step,
                                 "description": m.description} for m in modules], "defaultModules": default_modules,
                    "layoutFields": LAYOUT_FIELDS, "conditionColumns": CONDITION_PLAN_COLUMNS,
                    "layoutChoices": {"selection": SELECTION_OPTIONS, "control": CONTROL_OPTIONS,
                                      "reference": REFERENCE_OPTIONS}}

        if action == "legacy":
            result = launch_template_designer(request["family"], plate_format=request["plateFormat"],
                                              project_root=self.workspace)
            return {"message": f"Opened the plate designer (PID {result.pid}). Log: {result.log_path}"}
        if action == "conditions":
            rows = normalize_condition_plan(request.get("conditionRows", []))
            name = self.draft.experiment_name if self.draft else "condition_plan"
            return {"conditionRows": rows, "conditionMarkdown": condition_plan_markdown(rows, title=name),
                    "conditionCSV": condition_plan_csv(rows).decode("utf-8")}
        if action == "start":
            runs = [r for r in discover_runs(self.root) if r.path.resolve().parent == self.root]
            source = next((r for r in runs if r.name == request.get("source")), None)
            count = request["plateCount"]
            if request["mode"] == "edit":
                if source is None or not source.has_config:
                    raise ValueError("Choose a saved run with a master configuration.")
                return self.load_edit(source.path)
            if not 1 <= count <= 8:
                raise ValueError("Enter a plate count from 1 through 8.")
            proposal = propose_setup(mode=request["mode"], run_date=request["date"],
                                     family=request.get("family", ""), existing_runs=runs, source_run=source)
            result = initialize_setup(mode=request["mode"], edit_source=None, proposal=proposal,
                                      plate_format=request["plateFormat"], plate_count=count,
                                      default_plate_type=request["plateType"])
            yaml_text = result.config_text
            if request["mode"] == "new" and request.get("flow"):
                request = dict(request, modules={
                    m.step: m.key for m in discover_config_modules(self.workspace / "functions")
                    if m.file == "flow"})
                preview = self.build_yaml(self.root / result.draft.experiment_name, request,
                                          result.draft.plate_format)
                self.check_config(preview)
                yaml_text = preview.yaml_text
            if source is not None and request["mode"] == "clone":
                with TemporaryDirectory() as tmp:
                    preview = build_plate_setup_preview(result.draft, preview_root=tmp)
                    yaml_text = (preview.workbook_path.parent / "master_config.yaml").read_text()
            self.begin_draft(result.draft, source=source.path if source and request["mode"] == "clone" else None)
            return {**self.layout(), "conditionRows": result.condition_plan_rows, "yaml": yaml_text,
                    "strainSelections": self.initial_strain_selections}
        if action in {"open_config", "build_config", "review_config", "save_config"}:
            return self.configure_saved_run(request)

        if self.draft is None:
            raise ValueError("Create a setup draft first.")
        if action.startswith("strain_"):
            return self.strain_action(action, request)
        if action in {"select_wells", "edit_wells", "clear_wells", "plate_type", "copy", "paste",
                      "add_plate", "remove_plate"}:
            return self.update_layout(request)
        if action == "rename_preview":
            self.rename_preview = None
            self.check_edit_original()
            plan = plan_run_rename(self.draft.source_path, request["name"],
                                   experiment_root=self.root, project_root=self.workspace)
            token = uuid4().hex
            self.rename_preview = (token, plan)
            return {"token": token, "name": plan.destination.name,
                    "changes": [str(change.path.relative_to(self.workspace)) for change in plan.changes],
                    "families": plan.families}
        if action == "rename":
            if not self.rename_preview or request["token"] != self.rename_preview[0]:
                raise ValueError("Review the proposed rename first.")
            _, plan = self.rename_preview
            self.rename_preview = None
            with association_lock(plan.source):
                self.check_edit_original()
                snapshot = build_association_snapshot(plan.source)
                renamed = rename_run(plan, confirmed_name=request.get("overwriteName", ""),
                                     confirmed=request.get("confirmed", False), project_root=self.workspace)
                if snapshot:
                    store_associations(renamed.run_path, snapshot[0])
            return {**self.load_edit(renamed.run_path), "renamed": renamed.run_path.name,
                    "message": f"Renamed {renamed.previous_name}. Backup: {renamed.backup_path}"}
        if action == "build_yaml":
            preview = self.build_yaml(self.root / self.draft.experiment_name, request, self.draft.plate_format)
            self.check_config(preview)
            self.review = None
            return {"yaml": preview.yaml_text}
        if action in {"validate_yaml", "preview"}:
            if action == "preview":
                self.review = None
            yaml_text = request["yaml"]
            config = parse_master_config_draft(yaml_text,
                expected_data_file=f"{self.draft.experiment_name}.xlsx")
            self.check_config(config)
            if action == "validate_yaml":
                return {"message": "The master configuration is valid."}
            with TemporaryDirectory() as tmp:
                preview = build_plate_setup_preview(self.draft, preview_root=tmp)
                sheets = [{"name": sheet.name, "rows": [
                    [str(value) if value is not None else "" for value in row.values()]
                    for row in sheet.rows], "fills": [list(row.values()) for row in sheet.fills]}
                    for sheet in preview.sheets]
            token = uuid4().hex
            groups = groups_for(self.draft)
            selections = dict(request.get("strainSelections") or {})
            if self.draft.mode == "new":
                for key, group in groups.items():
                    if group["condition"] == MG1655_WT_PRESET["condition"] and not group["reporter"]:
                        selections.setdefault(key, {"host": "MG1655", "conditionNone": True})
            choices = self.strains.choices(groups, selections)
            self.review = (token, preview, config, yaml_text, request.get("conditionRows", []), choices)
            return {"token": token, "sheets": sheets}
        if action == "save":
            if not self.review or request["token"] != self.review[0]:
                raise ValueError("Review a current workbook preview before saving.")
            _, preview, config, yaml_text, rows, choices = self.review
            is_edit = self.draft.mode == "edit"
            spec = prepare_setup_save(
                draft=self.draft, workbook_preview=preview, confirmed=request.get("confirmed", False),
                overwrite_name=request.get("overwriteName", ""), edit_config_draft=config,
                edit_config_text=yaml_text, new_config_draft=config, new_config_text=yaml_text,
            )
            lock = association_lock(self.draft.source_path) if is_edit else nullcontext()
            with lock:
                if is_edit:
                    self.check_edit_original()
                if choices:
                    self.strains.choices(groups_for(self.draft), choices)
                saved = save_integrated_setup(self.draft, experiment_root=self.root,
                                               master_config_text=spec.master_config_text or yaml_text,
                                               condition_plan_rows=rows, overwrite_existing=spec.overwrite_existing)
                changed = {key for key in self.initial_strain_selections.keys() | choices.keys()
                           if choices.get(key) != self.initial_strain_selections.get(key)}
                write_associations(saved.run_path, choices, snapshot=self.association_snapshot, changed=changed)
            self.review = None
            self.rename_preview = None
            if is_edit:
                self.original = self.saved_setup_signature(saved.run_path)
                self.association_snapshot = build_association_snapshot(saved.run_path)
                self.initial_strain_selections = choices
            return {"saved": str(saved.run_path)}
        raise ValueError(f"Unknown setup action: {action}")

    def build_yaml(self, path, request, plate_format=None):
        modules = {m.key: m for m in discover_config_modules(self.workspace / "functions")}
        chosen = request["modules"]
        plotting = modules[chosen["plotting"]]
        if plotting.file == "flow":
            settings = plotting.params
            for key in ("histograms", "violins", "include_ratio"):
                if key in (request.get("flowOptions") or {}):
                    settings[key] = request["flowOptions"][key]
        return build_master_config_preview(
            path, data_import=modules[chosen["data_import"]],
            df_transform=modules[chosen["df_transform"]], plotting=plotting,
            data_analysis=[modules[key] for key in request.get("analysis", [])],
            plate_format=plate_format,
        )

    def configure_saved_run(self, request):
        action = request["action"]
        name = request["source"]
        path = self.root / name
        if name != path.name or name.startswith(".") or path.is_symlink() or not path.is_dir():
            raise ValueError("Select a saved experiment before writing its master configuration.")
        config_path = path / "master_config.yaml"
        current = config_path.read_text(encoding="utf-8") if config_path.is_file() else None
        if action in {"open_config", "build_config"}:
            self.standalone_config = (path, current, None, None)
            if action == "build_config":
                preview = self.build_yaml(path, request)
                self.check_config(preview)
                return {"yaml": preview.yaml_text}
            return {"yaml": current}
        if self.standalone_config is None or self.standalone_config[:2] != (path, current):
            raise ValueError("The master configuration changed on disk. Reload it before continuing.")
        _, _, token, preview = self.standalone_config
        if action == "review_config":
            self.standalone_config = (path, current, None, None)
            preview = parse_master_config_draft(request["yaml"], expected_data_file=f"{name}.xlsx")
            self.check_config(preview)
            token = uuid4().hex
            self.standalone_config = (path, current, token, preview)
            return {"token": token, "message": "The master configuration is valid."}
        if not token or request.get("token") != token or not request.get("confirmed"):
            raise ValueError("Review and confirm the master configuration before writing.")
        result = write_master_config(path, preview, experiment_root=self.root)
        self.standalone_config = (path, preview.yaml_text, None, None)
        message = f"Saved {result.config_path}." if result.changed else "The master configuration was unchanged."
        if result.backup_path:
            message += f" Backup: {result.backup_path}"
        return {"message": message}

    @staticmethod
    def check_config(preview):
        if not preview.valid:
            raise ValueError("\n".join(f"{issue.path}: {issue.message}" for issue in preview.issues
                                       if issue.severity == "error"))

    def begin_draft(self, draft, original=None, *, source=None):
        self.draft = draft
        self.review = self.clipboard = self.rename_preview = None
        self.original = original
        self.association_snapshot = build_association_snapshot(source) if source else None
        document = self.association_snapshot[0] if self.association_snapshot else {}
        groups = groups_for(draft)
        self.initial_strain_selections = {key: choice for key, choice in document.get("setupAssignments", {}).items()
                                          if key in groups}

    def strain_action(self, action, request):
        if action == "strain_catalog":
            return self.strains.handle(request, None, self.draft.experiment_name)
        group = groups_for(self.draft).get(request.get("strainGroup"))
        if group is None:
            raise ValueError("This condition is no longer in the plate layout.")
        return self.strains.handle(request, group, self.draft.experiment_name)

    def load_edit(self, path):
        original = self.saved_setup_signature(path)
        result = initialize_setup(mode="edit", edit_source=str(path), proposal=None,
                                  plate_format=96, plate_count=1, default_plate_type="Readout",
                                  experiment_root=self.root)
        if original != self.saved_setup_signature(path):
            raise ValueError("The saved setup changed during loading. Load the run again.")
        self.begin_draft(result.draft, original, source=path)
        return {**self.layout(), "conditionRows": result.condition_plan_rows, "yaml": result.config_text,
                "strainSelections": self.initial_strain_selections}

    @staticmethod
    def saved_setup_signature(path):
        return tuple(sha256((path / name).read_bytes()).digest() if (path / name).is_file() else None
                     for name in (*SETUP_FILES, f"{path.name}.md", "plate_layout.csv", ASSOCIATIONS_FILE))

    def check_edit_original(self):
        if self.draft.mode != "edit":
            raise ValueError("Load a saved run for editing first.")
        if self.original != self.saved_setup_signature(self.draft.source_path):
            raise ValueError("The saved setup or record changed. Reload the run before continuing.")

    def update_layout(self, request):
        action = request["action"]
        plate = request.get("plate", 1)
        wells = tuple(request.get("wells", ()))
        selection = prepare_well_editor_selection(self.draft, wells, plate=plate)
        if action == "select_wells":
            return {"wellValues": self.display_values(selection.values)}
        if action in {"copy", "paste"}:
            result = perform_clipboard_action(self.draft, action=action, selected_wells=wells,
                                              plate=plate, clipboard=self.clipboard)
            if action == "copy":
                self.clipboard = result.clipboard
                return {"message": result.message}
            updated, message = result.draft, result.message
        elif action in {"add_plate", "remove_plate"}:
            if action == "add_plate":
                if self.draft.num_plates >= 8:
                    raise ValueError("A layout supports up to eight plates.")
                resize = add_setup_plate(self.draft, plate_type=request["plateType"])
            else:
                resize = remove_selected_setup_plate(self.draft, plate=plate)
            updated, plate, message = resize.draft, resize.selected_plate, resize.message
            wells = ()
        else:
            if action == "plate_type":
                change = ChangePlateTypeAction(plate, request["plateType"], selection.targets)
            elif action == "clear_wells":
                change = ClearWellValuesAction(plate, selection.targets)
            else:
                values = request.get("values", {})
                preset = request.get("preset", "custom")
                if preset == "mg1655_wt":
                    values = MG1655_WT_PRESET
                    preset = "custom"
                change = ApplyWellValuesAction(plate, selection.targets, preset, tuple(values), values)
            result = perform_layout_action(self.draft, change)
            updated, message = result.draft, result.message
        self.draft = updated
        self.review = self.rename_preview = None
        values = prepare_well_editor_selection(self.draft, wells, plate=plate).values
        return {**self.layout(), "selectedPlate": plate, "wellValues": self.display_values(values), "message": message}

    @staticmethod
    def display_values(values):
        return {key: str(value) if value is not None else "" for key, value in values.items()}

    def layout(self):
        draft = self.draft
        groups = groups_for(draft)
        if self.association_snapshot:
            for linked in self.association_snapshot[0]["groups"]:
                group = groups.get(pair_id(linked["condition"]))
                if group and linked.get("status") == "linked":
                    codes = group.setdefault("previousStrains", [])
                    if linked["strainID"] not in codes:
                        codes.append(linked["strainID"])
        return {"name": draft.experiment_name, "mode": draft.mode, "strainGroups": list(groups.values()), "plates": [
            {"number": number, "kind": kind, "cells": plate_widget_cells(draft, number)}
            for number, kind in enumerate(draft.plate_types, 1)
        ]}
