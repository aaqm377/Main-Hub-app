"""Read-only Run Hub artifact browsing and portable report export."""

from pathlib import Path

from functions.main_hub.controller import regenerate_report
from functions.main_hub.plot_editor import list_editable_plot_recipes
from functions.main_hub.run_artifacts import describe_run_artifacts


class ResultsSession:
    def __init__(self, workspace: Path):
        self.workspace = workspace
        self.state = None

    def handle(self, run, request):
        action = request["action"]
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
