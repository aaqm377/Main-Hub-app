"""Read run-local conditions and index reviewed strain usage by physical run."""

from collections import defaultdict
from hashlib import sha256
import json

from library_catalog import catalog_id, plasmid_display_name
from setup_strains import (
    ASSOCIATION_SOURCES, ROLES, SetupStrains, association_lock, association_revision, layout_condition_groups,
    pair_id, review_association_group, store_associations,
)


def _blank(fields):
    return not fields.get("reporter") and (fields.get("condition", "").strip().casefold() == "blank"
                                           or fields.get("control", "").strip().casefold() == "blank")


def _condition_row(group):
    row = {key: group[key] for key in ("condition", "wells")}
    revision = sha256(json.dumps(row, sort_keys=True).encode()).hexdigest()
    return {**row, "id": f"{group['id']}-{revision}"}


def _plasmids(group, document, membership, records):
    roles_by_id = {}
    assignment = group.get("assignment") or document.get("setupAssignments", {}).get(pair_id(group["condition"]), {})
    has_saved_roles = assignment.get("strainID") == group["strainID"] and not assignment.get("direct")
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
        self.strains = SetupStrains(records.workspace, library=library)

    @staticmethod
    def _layout_groups(path):
        layout = path / "plate_layout.csv"
        if not layout.is_file():
            return []
        return [{**group, "status": "noStrain" if _blank(group["condition"]) else "needsReview", "evidence": ""}
                for _, group in layout_condition_groups(layout, include_legacy=True)]

    def conditions(self, path):
        revision = association_revision(path) if all((path / name).is_file() for name in ASSOCIATION_SOURCES) else None
        warning = None
        try:
            document = self.records.strain_associations(path)
        except (OSError, ValueError) as error:
            document = None
            warning = str(error)

        if document is None:
            groups = self._layout_groups(path)
            if warning and groups:
                warning += " Showing the last normalized plate layout."
            return {"rows": [{**_condition_row(group), "status": "needsReview", "plasmids": []}
                             for group in groups if not _blank(group["condition"])],
                    "warning": warning, "reviewRevision": revision if warning is None else None}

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
            assignment = group.get("assignment") or {}
            if group["status"] == "needsReview":
                assignment = document.get("setupAssignments", {}).get(pair_id(group["condition"]), {})
            if host := (group.get("host") or assignment.get("host") or "").strip():
                row["host"] = host
            if group["status"] == "linked":
                code = group["strainID"]
                key = code.casefold()
                record = records.get(key)
                available = record is not None and record["kind"] == "strain"
                host = (record["fields"].get("Host Strain", "").strip() if available else "") or row.get("host")
                row.update(host=host, strain={"id": key, "code": code, "host": host, "available": available},
                           plasmids=_plasmids(group, document, membership, records))
                if not available:
                    row["note"] = "Strain record unavailable in the Library."
                elif any(issue["field"] == "Plasmid(s)" for issue in issues[key]):
                    row["note"] = "The Library strain has unresolved plasmid references."
            rows.append(row)
        return {"rows": rows, "warning": warning, "reviewRevision": revision}

    def match_condition(self, path, request):
        with association_lock(path):
            if (not all((path / name).is_file() for name in ASSOCIATION_SOURCES)
                    or request.get("revision") != association_revision(path)):
                raise ValueError("The saved conditions changed. Refresh Conditions and try again.")
            document = self.records.strain_associations(path)
            if document is None:
                document = {"groups": self._layout_groups(path)}
            identifier = request["conditionID"]
            groups = document["groups"]
            for index, group in enumerate(groups):
                if _condition_row(group)["id"] == identifier:
                    break
            else:
                raise ValueError("This condition is no longer in the saved layout.")
            source = group["condition"]
            if group["status"] != "needsReview" or _blank(source):
                raise ValueError("This condition no longer needs a strain review.")
            fields = {role: source.get(role, "") for role in ROLES}
            action = request["strainSetup"]
            if action["action"] != "strain_save":
                return self.strains.handle(action, fields, path.name)
            selection = action.get("strainSelection") or {}
            if not (selection.get("strainID") or selection.get("noStrain")):
                raise ValueError("Choose a strain or mark this condition No strain before saving.")
            checked = self.strains.choices({identifier: fields}, {identifier: selection})
            if request["revision"] != association_revision(path):
                raise ValueError("The saved conditions changed. Refresh Conditions and try again.")
            groups[index] = review_association_group(group, checked[identifier])
            store_associations(path, document)
            return {}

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
