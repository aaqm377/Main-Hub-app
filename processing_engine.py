"""Native access to the shared pipeline planner and durable queue."""

from pathlib import Path
from uuid import uuid4

from functions.main_hub.controller import (
    build_selective_pipeline_plan, discover_runs, matching_source_files,
)
from functions.main_hub.job_manager import (
    cancel_pipeline_job, enqueue_pipeline_job, list_pipeline_jobs, read_pipeline_job_log,
)
from functions.main_hub.pipeline_submission import prepare_pipeline_submission


class ProcessingSession:
    def __init__(self, workspace: Path):
        self.workspace = workspace
        self.run_root = (workspace / "experiment_data").resolve()
        self.job_root = workspace / ".main_hub_jobs"
        self.reviewed = None

    def handle(self, request):
        action = request["action"]
        if action in {"jobs", "log", "cancel"}:
            if action == "jobs":
                return {"jobs": [self.job_row(job) for job in list_pipeline_jobs(
                    query=request.get("query", ""), job_root=self.job_root)]}
            if action == "log":
                return {"log": read_pipeline_job_log(request["job"], job_root=self.job_root)}
            return {"jobs": [self.job_row(cancel_pipeline_job(request["job"], job_root=self.job_root))]}

        runs = {run.name: run for run in discover_runs(self.run_root)
                if run.path.resolve().parent == self.run_root and run.has_config}
        if action == "runs":
            return {"runs": list(runs)}
        run = runs[request["run"]]
        drive = matching_source_files(run)
        raw = run.raw_files
        if action == "inputs":
            return {"sources": [{"path": str(path), "label": f"{path.name} · {origin}"}
                                for paths, origin in [(drive, "Drive"), (raw, "raw_data")] for path in paths],
                    "twoSources": run.requires_two_sources}

        if action not in {"plan", "enqueue"}:
            raise ValueError(f"Unknown processing action: {action}")
        selected = tuple(Path(request[key]).resolve() for key in ("primary", "secondary") if request.get(key))
        if len(set(selected)) != len(selected) or any(path not in {*drive, *raw} for path in selected):
            raise ValueError("Choose distinct source workbooks listed for this run.")
        pending = sum(path in drive and path.name not in {raw_file.name for raw_file in raw}
                      for path in selected)
        plan = build_selective_pipeline_plan(
            run, stage=request.get("stage"), use_recommendation=request["mode"] == "recommended",
            include_downstream=request["mode"] == "downstream", pending_import_file_count=pending,
        )
        if plan.ready:
            try:
                submission = prepare_pipeline_submission(
                    selected_run=run, pipeline_plan=plan, confirmed=True,
                    primary_source=request.get("primary"), secondary_source=request.get("secondary"),
                    drive_source_files=drive,
                )
            except ValueError as error:
                if action == "enqueue":
                    raise
                return {"reason": str(error), "stages": plan.stages}
        if action == "plan":
            token = uuid4().hex if plan.ready else None
            self.reviewed = (token, run.name, plan.stages, selected)
            return {"token": token, "reason": plan.reason, "stages": plan.stages}
        if not plan.ready:
            raise ValueError(plan.reason)
        token = request.get("token")
        if not token or self.reviewed != (token, run.name, plan.stages, selected):
            raise ValueError("The plan changed. Review it again before starting.")
        job = enqueue_pipeline_job(
            submission.run, stages=submission.stages, source_files=submission.source_files,
            copy_sources=submission.copy_sources, notify_when_complete=request.get("notify", True),
            job_root=self.job_root, project_root=self.workspace,
        )
        self.reviewed = None
        return {"jobs": [self.job_row(job)]}

    @staticmethod
    def job_row(job):
        return {"id": job.id, "run": job.run_name, "status": job.status,
                "progress": job.progress_percent, "stage": job.current_stage}
