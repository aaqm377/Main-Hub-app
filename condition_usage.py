"""Read run-local conditions and index reviewed strain usage by physical run."""

from collections import defaultdict
from hashlib import sha256
import json

from library_catalog import catalog_id, plasmid_display_name
from setup_strains import ROLES, layout_condition_groups, pair_id


def _blank(fields):
    return not fields.get("reporter") and (fields.get("condition", "").strip().casefold() == "blank"
                                           or fields.get("control", "").strip().casefold() == "blank")


def _condition_row(group):
    row = {key: group[key] for key in ("condition", "wells")}
    revision = sha256(json.dumps(row, sort_keys=True).encode()).hexdigest()
    return {**row, "id": f"{group['id']}-{revision}"}


def _plasmids(group, document, membership, records):
    roles_by_id = {}
    assignment = document.get("setupAssignments", {}).get(pair_id(group["condition"]), {})
    has_saved_roles = assignment.get("strainID") == group["strainID"]
    if has_saved_roles:
        for role in ROLES:
            for code in assignment.get(role + "Plasmids", []):
                roles_by_id.setdefault(catalog_id(code).casefold(), []).append(role)
    ids = roles_by_id if has_saved_roles else membership.get(group["strainID"].casefold(), ())
    result = []
    for key in ids:
        record = records.get(key)
        available = record is not None and record["kind"] == "plasmid"
        result.append({"id": key, "name": plasmid_display_name(record) if available else f"({catalog_id(key)})",
                       "roles": roles_by_id.get(key, []), "available": available})
    return result


class ConditionUsage:
    def __init__(self, records, library):
        self.records = records
        self.library = library

    def conditions(self, path):
        warning = None
        try:
            document = self.records.strain_associations(path)
        except (OSError, ValueError) as error:
            document = None
            warning = str(error)

        if document is None:
            layout = path / "plate_layout.csv"
            groups = [group for _, group in layout_condition_groups(layout, include_legacy=True)] if layout.is_file() else []
            if warning and groups:
                warning += " Showing the last normalized plate layout."
            return {"rows": [{**_condition_row(group), "status": "needsReview", "plasmids": []}
                             for group in groups if not _blank(group["condition"])], "warning": warning}

        with self.library.storage() as (_, _, library_state):
            records, links, issues, *_ = self.library.graph(library_state)
        membership = defaultdict(list)
        for link in links:
            if link["label"] == "Plasmid in strain":
                membership[link["target"]].append(link["source"])
        rows = []
        for group in document["groups"]:
            if _blank(group["condition"]):
                continue
            row = {**_condition_row(group), "status": group["status"], "plasmids": []}
            if group["status"] == "linked":
                code = group["strainID"]
                key = code.casefold()
                record = records.get(key)
                available = record is not None and record["kind"] == "strain"
                row.update(strain={"id": key, "code": code, "host": record["fields"].get("Host Strain") if available else None,
                                   "available": available},
                           plasmids=_plasmids(group, document, membership, records))
                if not available:
                    row["note"] = "Strain record unavailable in the Library."
                elif any(issue["field"] == "Plasmid(s)" for issue in issues[key]):
                    row["note"] = "The Library strain has unresolved plasmid references."
            rows.append(row)
        return {"rows": rows, "warning": warning}

    def experiments(self, strain, paths):
        key = catalog_id(strain).casefold()
        with self.library.storage() as (_, _, state):
            strain_record = state["local"].get(key) or state["imported"].get(key)
        if not strain_record or strain_record["kind"] != "strain":
            raise ValueError("Choose an existing strain to see its experiments.")

        runs, warnings = [], []
        for path in paths:
            if path.is_symlink():
                continue
            try:
                document = self.records.strain_associations(path, linked_strain=key)
            except (OSError, ValueError) as error:
                warnings.append(f"{path.name} · {error}")
                continue
            if document:
                rows = [_condition_row(group) for group in document["groups"] if not _blank(group["condition"])]
                if rows:
                    runs.append({"id": path.name, "rows": rows})
        return {"runs": runs, "warnings": warnings}
