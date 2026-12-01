"""Read-only Run Hub artifact browsing and portable report export."""

from pathlib import Path

from functions.main_hub.controller import regenerate_report
from functions.main_hub.plot_editor import list_editable_plot_recipes
from functions.main_hub.plot_iterations import (
    ITERATION_DIRECTORY, ITERATION_INDEX_NAME, PlotIterationError, inspect_plot_iterations,
)
from functions.main_hub.run_artifacts import describe_run_artifacts
from functions.plotting.plot_labels import is_analysis_plot


def _plot_gallery(run):
    results = (run.path / "results").resolve()
    warnings = []
    plots = []
    try:
        catalog = inspect_plot_iterations(run)
    except PlotIterationError as error:
        if ((results / ITERATION_DIRECTORY / ITERATION_INDEX_NAME).is_file()
                or any(results.glob("svg/**/plot_index.json"))):
            warnings.append(str(error))
    else:
        editable = {plot.id for plot in list_editable_plot_recipes(run)}
        analysis_indexes = {
            (baseline.id, index.get("output_stem"))
            for baseline in catalog.baselines
            for index in baseline.plot_indexes
            if is_analysis_plot(
                Path(str(index.get("relative_path") or "")), index.get("producer")
            )
        }
        for entry in catalog.plots:
            plot_id = f"{entry.identity.output_stem}:{entry.identity.plot_key}"
            canonical = next(
                (item for item in reversed(entry.iterations) if item.kind == "canonical"),
                entry.iterations[-1],
            )
            versions = []
            for iteration in reversed(entry.iterations):
                if iteration.kind == "canonical" and iteration.stale:
                    # The current PDF/SVG can reuse the old baseline's file name.
                    path = None
                else:
                    path = iteration.svg_path or iteration.pdf_path
                versions.append({
                    "id": f"{iteration.baseline_id}:{iteration.iteration}",
                    "label": f"{iteration.label} · {'Generated' if iteration.kind == 'canonical' else 'Saved edit'}",
                    "path": str(path) if path else None,
                    "page": iteration.page if path and path.suffix.casefold() == ".pdf" else None,
                    "editSource": iteration.kind == "edited",
                    "editable": bool(path and plot_id in editable and not iteration.stale),
                    "active": iteration.active,
                    "unavailable": ("This generated baseline was superseded." if iteration.stale and iteration.kind == "canonical"
                                    else "The plot file is missing."),
                })
            analysis = (canonical.baseline_id, entry.identity.output_stem) in analysis_indexes
            plots.append({
                "id": plot_id, "title": canonical.title, "group": entry.identity.output_stem,
                "number": canonical.page, "versions": versions,
                "numberPrefix": "A" if analysis else "",
            })
        plots.sort(key=lambda plot: (plot["group"].casefold(), plot["number"] or 0, plot["title"].casefold()))
    if not plots:
        # Older runs can still be browsed when they have generated files but no index.
        files = sorted((*results.glob("*.pdf"), *results.glob("svg/**/*.svg")))
        for file in files:
            path = file.resolve()
            if path.is_file() and path.is_relative_to(results):
                plots.append({
                    "id": str(path), "title": file.stem.replace("_", " "), "group": file.parent.name,
                    "versions": [{"id": str(path), "label": "Generated", "path": str(path),
                                  "editable": False, "editSource": False, "active": True}],
                })
    return {"plots": plots, "warnings": warnings}


class ResultsSession:
    def __init__(self, workspace: Path):
        self.workspace = workspace
        self.state = None

    def handle(self, run, request):
        action = request["action"]
        if action == "plot_gallery":
            return _plot_gallery(run)
        if action == "report":
            result = regenerate_report(run, project_root=self.workspace)
            if result.returncode != 0 or not run.hub_path.is_file():
                raise ValueError("Report generation failed. See main_hub_report.log in the run's results.")
            return {"path": str(run.hub_path)}
        if action == "overview":
            state = describe_run_artifacts(run, plot_count=len(list_editable_plot_recipes(run)))
            self.state = state
            return {
                "status": run.status, "path": str(run.path),
                "report": str(run.hub_path) if run.hub_path.is_file() else None,
                "summary": [f"{row['Item']} · {row['Count']} · {row['Detail']}" for row in state.summary_rows],
                "warnings": state.warnings,
                "files": [{"id": str(file.path), "label": file.label, "kind": file.kind, "size": file.size}
                          for file in state.artifacts],
                "tables": [{"id": sheet.id, "label": f"{sheet.section.title()} · {sheet.label}"}
                           for sheet in state.datasets] + [
                               {"id": "config", "label": "Configuration"},
                               {"id": "manifest", "label": "Manifest"},
                           ],
                "plates": (state.plate_setup or {}).get("sheets", []),
            }
        if action != "table":
            raise ValueError(f"Unknown results action: {action}")
        state = self.state
        if state is None or state.run.path != run.path:
            raise ValueError("Reload the run overview before browsing a table.")
        key = request["table"]
        if key in {"config", "manifest"}:
            table = state.config_table if key == "config" else state.manifest_table
            rows = table.get("rows", [])
            columns = ("path", "value", "type")
        else:
            sheet = next((sheet for sheet in state.datasets if sheet.id == key), None)
            if sheet is None:
                raise ValueError("Choose a workbook sheet.")
            rows = sheet.rows
            columns = tuple(rows[0]) if rows else ()
        query = request.get("query", "").casefold().strip()
        if query:
            rows = [row for row in rows if any(query in str(value).casefold() for value in row.values())]
        page = max(0, min(int(request.get("page", 0)), max(0, (len(rows) - 1) // 50)))
        return {"columns": columns, "rows": [[str(row.get(key, "")) for key in columns]
                                             for row in rows[page * 50:(page + 1) * 50]],
                "count": len(rows), "page": page}
