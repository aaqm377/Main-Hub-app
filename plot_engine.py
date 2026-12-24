"""Line-delimited JSON bridge from the native desktop app to plot services."""

from contextlib import redirect_stdout
import json
from pathlib import Path
import sys
from uuid import uuid4

WORKSPACE = Path.cwd().resolve()
sys.path.insert(0, str(WORKSPACE))

from functions.experiment_records.study_records import StudyRecordError, load_family_study, source_from_dossier
from functions.main_hub.controller import build_selective_pipeline_plan, describe_run, discover_runs
from functions.main_hub.condition_batch import batch_appearance_update
from functions.main_hub.condition_presets import condition_presets
from functions.main_hub.plot_edit_changes import LABELS, SECTION_FIELDS
from functions.main_hub.family_browser import discover_family_dossiers
from functions.main_hub.lifecycle import describe_experiment_lifecycle
from functions.main_hub.plot_gradients import GRADIENT_PALETTES
from functions.main_hub.plasmid_browser import discover_plasmid_maps
from functions.main_hub.search import build_workspace_search_index, search_workspace
from functions.main_hub.synthesis_browser import discover_family_synthesis_snapshots
from functions.main_hub.views.plot_style_controls import LINE_CHOICES, MARKER_CHOICES
from functions.plotting.legend_labels import legend_field_options
from functions.plotting.plot_labels import X_LABEL_FIELDS
from functions.main_hub.plot_editor import (
    PlotEditorError,
    _condition_line_series,
    apply_gradient_to_displayed_conditions,
    apply_master_visual_override,
    list_editable_plot_recipes,
    list_plot_editor_recreation_sources,
    master_visual_override_json,
    plot_editor_conditions,
    plot_editor_display_fields,
    plot_editor_fields_from_recreation,
    preview_plot_editor,
    save_plot_editor_preview,
    select_editable_plot_recipe,
    select_plot_editor_recreation_source,
)

from setup_engine import SetupSession
from processing_engine import ProcessingSession
from results_engine import ResultsSession
from record_engine import RecordSession
from markdown_preview import render_markdown_preview
from library_engine import LibrarySession
from condition_usage import ConditionUsage

VISIBLE_FIELDS = {
    section: tuple({"id": field, "label": LABELS.get(field, field.replace("_", " ").capitalize())}
                   for field in fields if not field.startswith("_") and field != "legend_label_fields")
    for section, fields in SECTION_FIELDS.items()
}
CONDITION_STYLE_CHOICES = {
    name: tuple({"id": token, "label": label} for label, token in choices.items())
    for name, choices in (("line", LINE_CHOICES), ("marker", MARKER_CHOICES))
}


def apply_batch_appearance(plot, fields, targets, changes):
    if not isinstance(targets, list) or not targets or any(not isinstance(item, str) for item in targets):
        raise PlotEditorError("Select at least one displayed condition for Batch Appearance.")
    if not set(targets).issubset(fields["included_conditions"]):
        raise PlotEditorError("Batch Appearance can only edit displayed conditions.")
    if not isinstance(changes, dict) or len(changes) != 1:
        raise PlotEditorError("Choose one appearance property to edit.")
    return batch_appearance_update(plot, fields, targets, changes)


class Session:
    def __init__(self):
        self.runs = {}
        self.preview = None
        self.setup = SetupSession(WORKSPACE)
        self.processing = ProcessingSession(WORKSPACE)
        self.results = ResultsSession(WORKSPACE)
        self.records = RecordSession(WORKSPACE)
        self.library = LibrarySession(WORKSPACE)
        self.conditions = ConditionUsage(self.records, self.library)

    def handle(self, request):
        action = request["action"]
        if action == "library":
            library = request["library"]
            if library["action"] == "strain_experiments":
                return {"strainExperiments": self.conditions.experiments(
                    library["id"], (run.path for run in self.runs.values()))}
            return self.library.handle(library)
        if action == "setup":
            return self.setup.handle(request["setup"])
        if action == "process":
            return self.processing.handle(request["processing"])
        if action == "runs":
            root = (WORKSPACE / "experiment_data").resolve()
            self.runs = {run.name: run for run in discover_runs(root) if run.path.parent == root}
            return list(self.runs)
        if action == "record_completion":
            return self.records.completion(run.path for run in self.runs.values())
        if action == "lifecycle":
            selected = self.runs.get(request.get("run"))
            run = describe_run(selected.path) if selected and selected.path.is_dir() and not selected.path.is_symlink() else None
            plan = build_selective_pipeline_plan(run, use_recommendation=True) if run and run.has_config else None
            lifecycle = describe_experiment_lifecycle(run, plan)
            unit = "flow acquisition(s)" if run and run.import_module == "extract_flow" else "raw workbook(s)"
            return {"status": run.status if run else "", "hasConfig": bool(run and run.has_config),
                    "summary": f"{run.run_date or 'Undated'} · {len(run.raw_files)} {unit}" if run else "",
                    "steps": [vars(step) for step in lifecycle.steps], "nextAction": lifecycle.next_action,
                    "resultsAvailable": lifecycle.results_available}
        if action == "workspace_search":
            dossiers = discover_family_dossiers(WORKSPACE / "docs/experiments/families")
            studies = self.family_studies(dossiers)
            index = build_workspace_search_index(self.runs.values(), dossiers, studies)
            return [{"id": hit.key, "kind": hit.kind, "target": hit.target_id,
                     "title": hit.title, "detail": hit.detail}
                    for hit in search_workspace(index, request.get("query", ""), limit=20)]
        if action == "plasmids":
            return [{"id": str(item.path), "title": item.identifier, "group": item.category,
                     "detail": item.name, "search": item.search_text, "path": str(item.path),
                     "links": [{"label": label, "path": str(path)} for label, path in item.resources]}
                    for item in discover_plasmid_maps()]
        if action == "studies":
            docs = WORKSPACE / "docs/experiments"
            dossiers = discover_family_dossiers(docs / "families")
            families = [
                {"id": "dossier:" + item.family_id, "title": f"{item.family_index} · {item.title}",
                 "group": "Family dossiers", "path": str(item.path), "body": item.body,
                 "detail": f"{len(item.run_ids)} runs · {item.conclusion_count} conclusions",
                 "runs": item.run_ids}
                for item in dossiers
            ]
            snapshots = [
                {"id": "synthesis:" + item.key, "title": f"{item.scope_id} · {item.version}",
                 "group": "Family syntheses", "path": str(item.path), "body": item.body,
                 "detail": f"{len(item.run_ids)} runs · {item.generated_at}", "runs": item.run_ids}
                for item in discover_family_synthesis_snapshots(docs / "syntheses")
            ]
            studies = [{"id": "study:" + item.source.family_id, "title": item.source.title,
                        "group": "Family studies", "path": str(item.path), "body": item.text,
                        "detail": "Current source" if item.source_is_current else "Stale source",
                        "runs": item.source.run_ids} for item in self.family_studies(dossiers)]
            return families + snapshots + studies
        if action == "study_markdown":
            path = Path(request["source"]).resolve()
            if path.suffix != ".md" or not path.is_relative_to(WORKSPACE / "docs/experiments"):
                raise ValueError("Choose a Markdown document from Study Hub.")
            return render_markdown_preview(path.read_text(encoding="utf-8"), path, WORKSPACE)
        run = self.runs[request["run"]]
        if not run.path.is_dir() or run.path.is_symlink():
            raise ValueError("This run moved. Refresh the experiment list.")
        if action == "results":
            return self.results.handle(describe_run(run.path), request["results"])
        if action == "record":
            record = request["record"]
            if record["action"] == "conditions":
                return {"conditions": self.conditions.conditions(run.path)}
            if record["action"] == "match_condition":
                return {"strainSetup": self.conditions.match_condition(run.path, record)}
            result = self.records.handle(run.path, record)
            if record["action"] == "markdown_preview":
                result = {"html": render_markdown_preview(
                    result["markdown"], result["canonicalPath"], WORKSPACE)}
            return result
        if action == "plots":
            return [{"id": plot.id, "label": plot.label} for plot in list_editable_plot_recipes(run)]

        plot = select_editable_plot_recipe(run, request["plot"])
        if plot is None:
            raise ValueError("The selected plot is unavailable. Reload the run.")
        if action == "save":
            token, pending_run, pending_plot, preview = self.preview or (None, None, None, None)
            if token is None or (token, pending_run, pending_plot) != (request["token"], run.name, plot.id):
                raise ValueError("Generate and review a fresh preview before saving.")
            saved = save_plot_editor_preview(run, preview)
            self.preview = None
            return saved.iteration

        sources = list_plot_editor_recreation_sources(run, plot)
        versions = [{"id": "", "label": f"v0 · {plot.title}"}]
        versions.extend({"id": source.id, "label": source.label} for source in sources if source.reusable)
        if action not in {"open", "preview", "apply_override", "apply_gradient", "apply_batch"}:
            raise ValueError(f"Unknown action: {action}")
        self.preview = None
        source = select_plot_editor_recreation_source(sources, request.get("source"))
        if source is not None and not source.reusable:
            raise ValueError(source.reuse_error or "This edit cannot be reopened.")
        fields = plot_editor_fields_from_recreation(plot, source)
        fields["_history_aux"] = {"endpoints": {}}
        if action != "open":
            if request["revision"] != plot.index_sha256:
                raise ValueError("The baseline changed. Reopen the plot before editing.")
            edits = request["fields"]
            if set(edits) != set(fields):
                raise ValueError("Invalid plot editor fields.")
            fields.update(edits)
        warnings = []
        if action == "apply_override":
            fields = apply_master_visual_override(
                plot, fields, fields["master_visual_override"], warnings=warnings)
        elif action == "apply_gradient":
            fields = apply_gradient_to_displayed_conditions(plot, fields)
        elif action == "apply_batch":
            batch = apply_batch_appearance(plot, fields, request.get("batchTargets"), request.get("changes"))
            fields = batch.fields
            warnings.extend(batch.warnings)

        preview = preview_plot_editor(run, plot, fields)
        token = None
        if action != "open":
            token = uuid4().hex
            self.preview = (token, run.name, plot.id, preview)
        condition_lines = _condition_line_series(plot)
        return {
            "fields": plot_editor_display_fields(plot, fields, preview.overrides),
            "versions": versions, "svg": preview.svg,
            "token": token, "revision": plot.index_sha256, "sections": VISIBLE_FIELDS,
            "conditions": [
                {"id": item.id, "label": item.label,
                 "hasLine": any(artist.get("role") != "uncertainty"
                                for artist in condition_lines.get(item.id, ()))}
                for item in plot_editor_conditions(plot)
            ],
            "conditionStyleChoices": CONDITION_STYLE_CHOICES,
            "presets": [{"id": item.id, "label": item.label, "conditions": item.condition_ids}
                        for item in condition_presets(plot.recipe)],
            "labelOptions": {"x_label_fields": X_LABEL_FIELDS,
                             "legend_identity_fields": legend_field_options(plot.recipe)},
            "gradientPalettes": GRADIENT_PALETTES,
            "override": master_visual_override_json(plot, preview.overrides),
            "warnings": warnings,
        }

    @staticmethod
    def family_studies(dossiers):
        studies = []
        for dossier in dossiers:
            try:
                source = source_from_dossier(family_id=dossier.family_id, title=dossier.title,
                                             dossier_path=dossier.path, run_ids=dossier.run_ids)
                study = load_family_study(source, directory=WORKSPACE / "docs/experiments/studies")
            except StudyRecordError:
                continue
            if study is not None:
                studies.append(study)
        return studies


if __name__ == "__main__":
    session = Session()
    for line in sys.stdin:
        try:
            with redirect_stdout(sys.stderr):
                result = {"value": session.handle(json.loads(line))}
        except Exception as error:
            result = {"error": str(error)}
        print(json.dumps(result), flush=True)
