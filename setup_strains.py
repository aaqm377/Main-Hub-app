"""Match setup condition pairs to Library strains and save the resulting well links."""

from collections import defaultdict
import csv
from hashlib import sha256
import json
import os
import re
from tempfile import NamedTemporaryFile

from library_catalog import catalog_id
from library_engine import LibrarySession


ASSOCIATIONS_FILE = "strain_associations.json"
ROLES = ("condition", "reporter")
DETAILS = (
    *ROLES, "selection", "parameter_1", "parameter_1_value", "parameter_1_units",
    "parameter_2", "parameter_2_value", "parameter_2_units", "control", "reference",
)


def pair_id(row):
    return json.dumps([str(row.get(field) or "").strip() for field in ROLES],
                      ensure_ascii=False, separators=(",", ":"))


def groups_for(draft):
    pairs = {}
    for record in draft.records:
        key = pair_id(record)
        condition, reporter = json.loads(key)
        if not (condition or reporter):
            continue
        group = pairs.setdefault(key, {"id": key, "condition": condition, "reporter": reporter, "wells": {}})
        group["wells"].setdefault(int(record["plate"]), []).append(str(record["well"]))
    for group in pairs.values():
        group["wells"] = [{"plate": plate, "wells": wells} for plate, wells in group["wells"].items()]
    return pairs


def _host(value):
    return " ".join(value.casefold().split())


def _membership(records, links):
    membership = defaultdict(set)
    for link in links:
        if link["label"] == "Plasmid in strain":
            membership[link["target"]].add(records[link["source"]]["id"])
    return membership


class SetupStrains:
    def __init__(self, workspace, library=None):
        self.library = library or LibrarySession(workspace)

    def catalog(self):
        with self.library.storage() as (_, _, state):
            records, *_ = self.library.graph(state)
        plasmids = [{"id": row["id"], "name": row["title"]} for row in records.values() if row["kind"] == "plasmid"]
        return sorted(plasmids, key=lambda row: row["id"].casefold())

    @staticmethod
    def _inputs(group, selection, records):
        host = selection.get("host", "").strip()
        if not host:
            raise ValueError("Enter the host strain before verifying this condition.")
        plasmids = set()
        for role in ROLES:
            values = selection.get(role + "Plasmids", [])
            if not isinstance(values, list) or not all(isinstance(value, str) for value in values):
                raise ValueError("Choose plasmids from the Library.")
            if group[role] and not values and not selection.get(role + "None"):
                raise ValueError(f"Choose the {role} plasmids or select No plasmid for that role.")
            for value in values:
                record = records.get(catalog_id(value).casefold())
                if record is None or record["kind"] != "plasmid":
                    raise ValueError(f"{value} is unavailable. Choose a registered plasmid.")
                plasmids.add(record["id"])
        return host, plasmids

    def _matches(self, group, selection, records, links, issues):
        host, plasmids = self._inputs(group, selection, records)
        membership = _membership(records, links)
        return [{"id": strain["id"], "location": " · ".join(
                    f"{name} {strain['fields'][name]}" for name in ("Box", "Position") if strain["fields"].get(name))
                    or ("Unsaved strain" if key.endswith("u") else "Location not recorded")}
                for key, strain in sorted(records.items())
                if strain["kind"] == "strain"
                and _host(strain["fields"].get("Host Strain", "")) == _host(host)
                and membership[key] == plasmids
                and not any(problem["field"] == "Plasmid(s)" for problem in issues[key])]

    def verify(self, group, selection):
        with self.library.storage() as (_, _, state):
            records, links, issues, *_ = self.library.graph(state)
            return self._matches(group, selection, records, links, issues)

    def choices(self, groups, payload):
        """Recheck finalized choices before preview and before setup save."""
        with self.library.storage() as (_, _, state):
            records, links, issues, *_ = self.library.graph(state)
            saved = {}
            for key, selection in payload.items():
                if key not in groups:
                    raise ValueError("A selected condition was removed. Review the current plate layout.")
                if selection.get("noStrain"):
                    saved[key] = {"noStrain": True}
                    continue
                if strain := selection.get("strainID"):
                    matches = self._matches(groups[key], selection, records, links, issues)
                    if strain not in {match["id"] for match in matches}:
                        raise ValueError(f"{strain} no longer matches the selected host and plasmids. Verify again.")
                if any(selection.values()):
                    saved[key] = selection
            return saved

    def add_plasmid(self, fields):
        code = catalog_id(fields.get("Plasmid Code"))
        if not re.fullmatch(r"pAQM\d{3,}E", code):
            raise ValueError("Enter a reviewed external plasmid ID such as pAQM001E.")
        name = fields.get("Plasmid Name", "").strip()
        if not name:
            raise ValueError("Enter the plasmid name.")
        with self.library.storage() as (_, revision, state):
            records, *_ = self.library.graph(state)
            if any(record["kind"] == "plasmid" and _host(record["title"]) == _host(name)
                   for record in records.values()):
                raise ValueError("A plasmid with that name is already in the Library. Choose the existing entry.")
        self.library.handle({"action": "create_table", "kind": "plasmid", "revision": revision,
                             "fields": {"Plasmid Code": code, "Plasmid Name": name}})
        return code

    def create_strain(self, group, selection, run):
        with self.library.storage() as (_, revision, state):
            records, links, issues, *_ = self.library.graph(state)
            host, plasmids = self._inputs(group, selection, records)
            if self._matches(group, selection, records, links, issues):
                raise ValueError("A matching strain already exists. Verify again to choose it.")
            latest = max((int(key[4:-1]) for key in records if re.fullmatch(r"saqm\d+u", key)), default=0)
        code = f"sAQM{latest + 1:03d}U"
        self.library.handle({"action": "create_table", "kind": "strain", "revision": revision,
                             "fields": {"Strain Code": code, "Host Strain": host,
                                        "Plasmid(s)": ", ".join(sorted(plasmids)),
                                        "Notes": f"Unsaved strain registered during Plate Layout setup for {run}."}})
        return code


def read_setup_assignments(run_path):
    sidecar = run_path / ASSOCIATIONS_FILE
    if not sidecar.exists():
        return {}, True
    try:
        document = json.loads(sidecar.read_text(encoding="utf-8"))
        assignments = document.get("setupAssignments")
        if not isinstance(assignments, dict) or document.get("schema") != 1 or document.get("run") != run_path.name:
            return None, False
    except (OSError, ValueError, AttributeError):
        return None, False
    for filename, key in (("plate_setup.xlsx", "plateSetupSHA256"), ("plate_layout.csv", "plateLayoutSHA256")):
        source = run_path / filename
        if not source.is_file() or sha256(source.read_bytes()).hexdigest() != document.get(key):
            return assignments, False
    return assignments, True


def layout_condition_groups(layout, *, include_legacy=False):
    buckets = {}
    with layout.open(newline="", encoding="utf-8-sig") as file:
        for well in csv.DictReader(file):
            key = pair_id(well)
            if well["occupied"] != "true" or key == '["",""]':
                continue
            condition = {field: well[field] for field in DETAILS if well[field]}
            if include_legacy:
                extra = json.loads(well.get("unparsed_lines_json") or "[]")
                if extra:
                    condition["Legacy treatment or extra source text"] = "\n".join(extra)
            signature = (key, tuple(condition.items()))
            bucket = buckets.setdefault(signature, {})
            plate = (int(well["plate"]), well["plate_type"] or "Role pending", well["source_sheet"])
            bucket.setdefault(plate, []).append(well["well"])
    return [(key, {
        "id": str(number),
        "condition": dict(details),
        "wells": [{"plate": plate, "role": role, "sheet": sheet, "wells": wells}
                  for (plate, role, sheet), wells in plates.items()],
    }) for number, ((key, details), plates) in enumerate(buckets.items(), 1)]


def write_associations(run_path, assignments):
    layout = run_path / "plate_layout.csv"
    workbook = run_path / "plate_setup.xlsx"
    buckets = layout_condition_groups(layout)
    if set(assignments) - {key for key, _ in buckets}:
        raise ValueError("Saved Plate Setup did not contain every associated condition.")
    groups = []
    for key, group in buckets:
        choice = assignments.get(key, {})
        strain = choice.get("strainID")
        condition = group["condition"]
        no_strain = choice.get("noStrain") or (condition.get("condition", "").casefold() == "blank"
                                              and not condition.get("reporter"))
        group["status"] = "linked" if strain else "noStrain" if no_strain else "needsReview"
        group["evidence"] = "Verified during Plate Layout setup." if strain else ""
        if strain:
            group["strainID"] = strain
        elif not no_strain:
            group["reason"] = "Verify the strain for this condition in Plate Layout."
        groups.append(group)
    document = {"schema": 1, "run": run_path.name,
                "plateLayoutSHA256": sha256(layout.read_bytes()).hexdigest(),
                "plateSetupSHA256": sha256(workbook.read_bytes()).hexdigest(),
                "groups": groups, "setupAssignments": assignments}
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=run_path,
                            prefix=".strain-associations-", delete=False) as file:
        temporary = file.name
        try:
            json.dump(document, file, indent=2, ensure_ascii=False)
            file.write("\n")
            file.flush()
            os.replace(temporary, run_path / ASSOCIATIONS_FILE)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
