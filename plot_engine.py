"""Line-delimited JSON bridge from the native desktop app to plot services."""

from contextlib import redirect_stdout
import json
from pathlib import Path
import sys
from uuid import uuid4

WORKSPACE = Path.cwd().resolve()
sys.path.insert(0, str(WORKSPACE))

from functions.main_hub.controller import discover_runs
from functions.main_hub.condition_batch import batch_appearance_update
from functions.main_hub.condition_presets import condition_presets
from functions.main_hub.plot_edit_changes import LABELS, SECTION_FIELDS
from functions.main_hub.family_browser import discover_family_dossiers
from functions.main_hub.plasmid_browser import discover_plasmid_maps
from functions.main_hub.synthesis_browser import discover_family_synthesis_snapshots
from functions.plotting.legend_labels import legend_field_options
from functions.plotting.plot_labels import X_LABEL_FIELDS
from functions.main_hub.plot_editor import (
    apply_gradient_to_displayed_conditions,
    apply_master_visual_override,
    list_editable_plot_recipes,
    list_plot_editor_recreation_sources,
    master_visual_override_json,
    plot_editor_conditions,
    plot_editor_fields_from_recreation,
    preview_plot_editor,
    save_plot_editor_preview,
    select_editable_plot_recipe,
    select_plot_editor_recreation_source,
)

from setup_engine import SetupSession
from processing_engine import ProcessingSession
from results_engine import ResultsSession

VISIBLE_FIELDS = {
    section: tuple({"id": field, "label": LABELS.get(field, field.replace("_", " ").capitalize())}
                   for field in fields if not field.startswith("_"))
    for section, fields in SECTION_FIELDS.items()
}


class Session:
    def __init__(self):
        self.runs = {}
        self.preview = None
        self.setup = SetupSession(WORKSPACE)
        self.processing = ProcessingSession(WORKSPACE)
        self.results = ResultsSession(WORKSPACE)

    def handle(self, request):
        action = request["action"]
        if action == "setup":
            return self.setup.handle(request["setup"])
        if action == "process":
            return self.processing.handle(request["processing"])
        if action == "runs":
            self.runs = {
                run.name: run for run in discover_runs(WORKSPACE / "experiment_data")
                if (run.has_config or run.has_results) and run.path.resolve().parent == WORKSPACE / "experiment_data"
            }
            return list(self.runs)
        if action == "plasmids":
            return [{"id": str(item.path), "title": item.identifier, "group": item.category,
                     "detail": item.name, "search": item.search_text, "path": str(item.path),
                     "links": [{"label": label, "path": str(path)} for label, path in item.resources]}
                    for item in discover_plasmid_maps()]
        if action == "studies":
            docs = WORKSPACE / "docs/experiments"
            families = [
                {"id": "dossier:" + item.family_id, "title": f"{item.family_index} · {item.title}",
                 "group": "Family dossiers", "path": str(item.path), "body": item.body,
                 "detail": f"{len(item.run_ids)} runs · {item.conclusion_count} conclusions",
                 "runs": item.run_ids}
                for item in discover_family_dossiers(docs / "families")
            ]
            snapshots = [
                {"id": "synthesis:" + item.key, "title": f"{item.scope_id} · {item.version}",
                 "group": "Family syntheses", "path": str(item.path), "body": item.body,
                 "detail": f"{len(item.run_ids)} runs · {item.generated_at}", "runs": item.run_ids}
                for item in discover_family_synthesis_snapshots(docs / "syntheses")
            ]
            return families + snapshots
        run = self.runs[request["run"]]
        if action == "results":
            return self.results.handle(run, request["results"])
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
        versions = [{"id": source.id, "label": source.label} for source in sources if source.reusable]
        if action not in {"open", "preview", "apply_override", "apply_gradient", "apply_batch"}:
            raise ValueError(f"Unknown action: {action}")
        self.preview = None
        source = select_plot_editor_recreation_source(sources, request.get("source"))
        if source is not None and not source.reusable:
            raise ValueError(source.reuse_error or "This edit cannot be reopened.")
        fields = plot_editor_fields_from_recreation(plot, source)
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
            batch = batch_appearance_update(plot, fields, fields["included_conditions"], request["changes"])
            fields = batch.fields
            warnings.extend(batch.warnings)

        preview = preview_plot_editor(run, plot, fields)
        token = None
        if action != "open":
            token = uuid4().hex
            self.preview = (token, run.name, plot.id, preview)
        return {
            "fields": fields, "versions": versions, "svg": preview.svg,
            "token": token, "revision": plot.index_sha256, "sections": VISIBLE_FIELDS,
            "conditions": [{"id": item.id, "label": item.label} for item in plot_editor_conditions(plot)],
            "presets": [{"id": item.id, "label": item.label, "conditions": item.condition_ids}
                        for item in condition_presets(plot.recipe)],
            "labelOptions": {"x_label_fields": X_LABEL_FIELDS, "legend_label_fields": X_LABEL_FIELDS,
                             "legend_identity_fields": legend_field_options(plot.recipe)},
            "override": master_visual_override_json(plot, preview.overrides),
            "warnings": warnings,
        }


if __name__ == "__main__":
    session = Session()
    for line in sys.stdin:
        try:
            with redirect_stdout(sys.stderr):
                result = {"value": session.handle(json.loads(line))}
        except Exception as error:
            result = {"error": str(error)}
        print(json.dumps(result), flush=True)
