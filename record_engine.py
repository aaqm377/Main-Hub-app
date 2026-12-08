"""Native Run Hub access to the shared record and evidence services."""

from dataclasses import asdict
from hashlib import sha256
import json
from uuid import uuid4

from functions.experiment_records.interactive_fit_evidence import (
    InteractiveFitSvg,
    list_interactive_fit_svgs,
)
from functions.experiment_records.manual_evidence import (
    PlotIterationSvg,
    list_downloaded_svgs,
    list_plot_iteration_svgs,
    plan_interactive_fit_evidence,
    plan_manual_svg_evidence,
    plan_plot_iteration_evidence,
    write_manual_svg_evidence,
)
from functions.experiment_records.record_editor import (
    EDITABLE_ENTRY_SECTIONS,
    EDITABLE_TEXT_SECTIONS,
    FIGURE_REFERENCE,
    RecordEditError,
    RecordEntry,
    RecordField,
    RecordUpdate,
    load_experiment_record,
    merge_conclusion_evidence,
    new_record_entry,
    plan_record_update,
    render_record_update,
    write_record_update,
)
from functions.experiment_records.research_records import ENTITY_TEMPLATES, RUN_ID
from setup_strains import ASSOCIATIONS_FILE


def _evidence_fields(value, available_figures):
    references = tuple(dict.fromkeys(FIGURE_REFERENCE.findall(value)))
    return {
        "details": merge_conclusion_evidence(value, [ref for ref in references if ref not in available_figures]),
        "figureIDs": [ref for ref in references if ref in available_figures],
    }


def _encode_entry(entry, available_figures):
    fields = list(entry.fields)
    existing = {field.name for field in fields}
    required = (*ENTITY_TEMPLATES[entry.section][2], "Status")
    fields.extend(RecordField(name, "") for name in required if name not in existing)
    encoded = {
        "id": entry.id, "title": entry.title, "notes": entry.notes,
        "fields": [vars(field) for field in fields],
    }
    if entry.section == "Conclusions":
        value = next((field.value for field in entry.fields if field.name == "Evidence"), "")
        encoded["evidence"] = _evidence_fields(value, available_figures)
    return encoded


def _decode_entry(section, encoded, available_figures):
    fields = []
    for field in encoded["fields"]:
        name, value = field["name"], field["value"]
        if section == "Conclusions" and name == "Evidence":
            evidence = encoded["evidence"]
            if evidence != _evidence_fields(value, available_figures):
                references = [*evidence["figureIDs"], *FIGURE_REFERENCE.findall(evidence["details"])]
                value = merge_conclusion_evidence(evidence["details"], references)
        fields.append(RecordField(name, value))
    return RecordEntry(encoded["id"].strip(), section, encoded["title"].strip(), tuple(fields), encoded["notes"])


def _sources(run_path):
    return {
        f"{kind}:{source.relative_path.as_posix()}": (kind, source)
        for kind, sources in (
            ("Downloaded SVG", list_downloaded_svgs(run_path)),
            ("Saved iteration", list_plot_iteration_svgs(run_path)),
            ("Interactive fit", list_interactive_fit_svgs(run_path)),
        )
        for source in sources
    }


class RecordSession:
    def __init__(self, workspace):
        self.workspace = workspace
        self.root = (workspace / "experiment_data").resolve()
        self.review = None

    def completion(self, run_paths):
        try:
            from functions.experiment_records.record_completion import historical_completion_notes, record_gaps
        except ModuleNotFoundError as error:
            if error.name != "functions.experiment_records.record_completion":
                raise
            raise RecordEditError("Update this experiments workspace to use Record Completion.") from error
        historical = historical_completion_notes(self.workspace)
        rows = {}
        pending_strain_runs = set()
        for path in run_paths:
            run = path.name
            if not (RUN_ID.fullmatch(run) or (path / f"{run}.md").is_file()):
                continue
            try:
                associations = self._read_strain_associations(path)
            except (OSError, ValueError):
                associations = None
            if self._pending_strain_groups(associations):
                pending_strain_runs.add(run)
            try:
                record, _ = self._load(path)
            except (OSError, ValueError, KeyError) as error:
                rows[run] = {
                    "run": run, "title": run, "status": "unavailable", "figures": 0,
                    "gaps": [], "companions": [], "history": historical.get(run, []), "error": str(error),
                }
                continue
            canonical = record.canonical_run
            if canonical not in rows:
                gaps = record_gaps(record)
                status = "needsFigures" if not record.figures else "needsInformation" if gaps else "noGaps"
                rows[canonical] = {
                    "run": canonical, "title": str(record.metadata.get("title", canonical)), "status": status,
                    "figures": len(record.figures), "gaps": [asdict(gap) for gap in gaps],
                    "companions": [], "history": historical.get(canonical, []),
                }
            if record.is_mirror:
                rows[canonical]["companions"].append(run)
        for row in rows.values():
            row["pendingStrainRuns"] = [run for run in (row["run"], *sorted(row["companions"]))
                                        if run in pending_strain_runs]
        return sorted(rows.values(), key=lambda row: row["run"])

    def _load(self, run_path):
        if run_path.resolve().parent != self.root:
            raise RecordEditError("Select a run from this workspace.")
        record = load_experiment_record(run_path)
        manifest = (record.canonical_note_path.parent / record.metadata["evidence_manifest"]).resolve()
        if not record.canonical_note_path.resolve().is_relative_to(self.root) or not manifest.is_relative_to(self.root):
            raise RecordEditError("The canonical record and its evidence manifest must be inside this workspace.")
        revision = record.source_sha256 + ":" + sha256(manifest.read_bytes()).hexdigest()
        return record, revision

    def _document(self, run_path):
        record, revision = self._load(run_path)
        figures = {figure.id for figure in record.figures}
        sources = []
        source_error = None
        try:
            for key, (kind, source) in _sources(run_path).items():
                sources.append({
                    "id": key, "title": source.title, "kind": kind,
                    "path": source.relative_path.as_posix(),
                })
        except (OSError, ValueError) as error:
            source_error = str(error)
        return {
            "canonicalPath": str(record.canonical_note_path),
            "canonicalRun": record.canonical_run,
            "isMirror": record.is_mirror,
            "revision": revision,
            "warnings": [str(issue) for issue in record.validation_issues],
            "narrative": [{"name": section.name, "text": section.content}
                          for section in record.sections if section.name in EDITABLE_TEXT_SECTIONS],
            "sections": [{"name": section.name,
                          "entries": [_encode_entry(entry, figures) for entry in record.entries_for(section.name)]}
                         for section in record.sections if section.name in EDITABLE_ENTRY_SECTIONS],
            "figures": [{"id": figure.id, "caption": figure.caption,
                         "path": str(figure.snapshot_path), "supports": figure.supports}
                        for figure in record.figures],
            "sources": sources, "sourceError": source_error,
        }

    def _read_strain_associations(self, run_path):
        if run_path.resolve().parent != self.root:
            raise RecordEditError("Select a run from this workspace.")
        path = run_path / ASSOCIATIONS_FILE
        if not path.is_file():
            return None
        document = json.loads(path.read_text(encoding="utf-8"))
        if (not isinstance(document, dict) or document.get("schema") != 1 or document.get("run") != run_path.name
                or not isinstance(document.get("groups"), list)
                or any(not isinstance(group, dict) for group in document["groups"])):
            raise RecordEditError("The strain associations belong to a different run or format.")
        return document

    @staticmethod
    def _pending_strain_groups(document):
        groups = []
        for group in (document or {}).get("groups", []):
            if group.get("status") != "needsReview":
                continue
            fields = group.get("condition") or {}
            if not isinstance(fields, dict):
                continue
            condition = str(fields.get("condition") or "").strip().casefold()
            reporter = str(fields.get("reporter") or "").strip()
            if reporter or (condition and condition != "blank"):
                groups.append(group)
        return groups

    def strain_associations(self, run_path, *, linked_strain=None):
        document = self._read_strain_associations(run_path)
        if document is None:
            return None
        if linked_strain is not None:
            groups = [group for group in document["groups"] if group.get("status") == "linked"
                      and (group.get("strainID") or "").casefold() == linked_strain.casefold()]
            if not groups:
                return None
            document = {**document, "groups": groups}
        for filename, digest_key in (("plate_layout.csv", "plateLayoutSHA256"),
                                     ("plate_setup.xlsx", "plateSetupSHA256")):
            source = run_path / filename
            if not source.is_file() or sha256(source.read_bytes()).hexdigest() != document.get(digest_key):
                raise RecordEditError("Plate Setup changed after strain review. Recheck the wells before using these links.")
        return document

    def handle(self, run_path, request):
        action = request["action"]
        if action == "strain_associations":
            return {"strainAssociations": self.strain_associations(run_path)}
        if action == "pending_strain_associations":
            document = self.strain_associations(run_path)
            return {"strainAssociations": {"groups": self._pending_strain_groups(document)}}
        if action == "load":
            return {"document": self._document(run_path)}

        record, revision = self._load(run_path)
        if request.get("revision") != revision:
            raise RecordEditError("The record or evidence manifest changed on disk. Reload the record before continuing.")
        figures = {figure.id for figure in record.figures}

        if action == "new_entry":
            entry = new_record_entry(request["section"], tuple(request["existingIDs"]))
            return {"entry": _encode_entry(entry, figures)}
        if action in {"markdown_preview", "review"}:
            if action == "review":
                self.review = None
            changes = request["changes"]
            texts = changes.get("texts", {})
            sections = {
                section: tuple(_decode_entry(section, entry, figures) for entry in entries)
                for section, entries in changes.get("entries", {}).items()
            }
            update = RecordUpdate(text_by_section=texts, entries_by_section=sections)
            if action == "markdown_preview":
                candidate = render_record_update(record, update, validate_entries=False)
                return {"markdown": candidate, "canonicalPath": record.canonical_note_path}
            if not texts and not sections:
                return {"review": {"changed": False, "token": None, "diff": "", "issues": []}}
            plan = plan_record_update(record, update)
            token = uuid4().hex if plan.changed and plan.valid else None
            if token:
                self.review = (run_path, revision, token, plan)
            return {"review": {"changed": plan.changed, "token": token, "diff": plan.diff_text,
                               "issues": [str(issue) for issue in plan.blocking_issues]}}
        if action == "save":
            details = (run_path, revision, request.get("token"))
            if not request.get("confirmed") or not self.review or details != self.review[:3]:
                raise RecordEditError("Review and confirm the current Markdown diff before saving.")
            plan = self.review[3]
            self.review = None
            saved = write_record_update(plan)
            return {"document": self._document(run_path), "message": f"Saved {saved.name}."}
        if action == "curate":
            selection = _sources(run_path).get(request["source"])
            if selection is None:
                raise RecordEditError("The evidence source is unavailable. Reload the record to refresh the sources.")
            _, source = selection
            kwargs = {"source_run_path": run_path, "caption": request["caption"]}
            if isinstance(source, PlotIterationSvg):
                plan = plan_plot_iteration_evidence(record, source=source, **kwargs)
            elif isinstance(source, InteractiveFitSvg):
                plan = plan_interactive_fit_evidence(record, source=source, **kwargs)
            else:
                plan = plan_manual_svg_evidence(record, source_relative_path=source.relative_path, **kwargs)
            write_manual_svg_evidence(plan)
            self.review = None
            return {"document": self._document(run_path), "message": f"Created {plan.figure_id} as curated evidence."}
        raise RecordEditError(f"Unknown experiment record action: {action}")
