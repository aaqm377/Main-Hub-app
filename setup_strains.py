"""Match setup condition pairs to Library strains and save the resulting well links."""

from collections import defaultdict
from contextlib import contextmanager
import csv
import fcntl
from hashlib import sha256
import json
import os
import re
from tempfile import NamedTemporaryFile

from library_catalog import catalog_id
from library_engine import LibrarySession, catalog_display_values
from library_field_types import FIELD_TYPES


ASSOCIATIONS_FILE = "strain_associations.json"
ROLES = ("condition", "reporter")
DETAILS = (
    *ROLES, "selection", "parameter_1", "parameter_1_value", "parameter_1_units",
    "parameter_2", "parameter_2_value", "parameter_2_units", "control", "reference",
)
ASSOCIATION_SOURCES = {"plate_layout.csv": "plateLayoutSHA256", "plate_setup.xlsx": "plateSetupSHA256"}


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


def _strain_location(strain):
    fields = strain["fields"]
    location = " · ".join(f"{field} {fields[field]}" for field in ("Box", "Position") if fields.get(field))
    return location or ("Unsaved strain" if strain["id"].endswith("U") else "Location not recorded")


class SetupStrains:
    def __init__(self, workspace, library=None):
        self.library = library or LibrarySession(workspace)

    def catalog(self):
        with self.library.storage() as (_, _, state):
            records, *_ = self.library.graph(state)
        plasmids = [{"id": row["id"], "name": row["title"]} for row in records.values() if row["kind"] == "plasmid"]
        hosts = {_host(name): name for name in FIELD_TYPES["strain"]["Host Strain"]["choices"]}
        for row in records.values():
            if row["kind"] == "strain" and (name := row["fields"].get("Host Strain", "").strip()):
                hosts.setdefault(_host(name), name)
        return {"strainPlasmids": sorted(plasmids, key=lambda row: row["id"].casefold()),
                "strainHosts": sorted(hosts.values(), key=str.casefold)}

    def strain_directory(self):
        with self.library.storage() as (_, _, state):
            records, links, issues, *_ = self.library.graph(state)
        displayed = catalog_display_values(records, links, issues)
        directory = []
        for key, record in sorted(records.items()):
            if record["kind"] != "strain":
                continue
            code, fields = record["id"], record["fields"]
            plasmids = displayed.get(key, {}).get("Plasmid(s)", fields.get("Plasmid(s)", ""))
            location = _strain_location(record)
            directory.append({"id": code, "host": fields.get("Host Strain", ""), "plasmids": plasmids,
                              "location": location, "notes": fields.get("Notes", ""),
                              "search": " ".join((code, location, plasmids, *fields.values()))})
        return directory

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
        return [{"id": strain["id"], "location": _strain_location(strain)}
                for key, strain in sorted(records.items())
                if strain["kind"] == "strain"
                and _host(strain["fields"].get("Host Strain", "")) == _host(host)
                and membership[key] == plasmids
                and not any(problem["field"] == "Plasmid(s)" for problem in issues[key])]

    def verify(self, group, selection):
        with self.library.storage() as (_, _, state):
            records, links, issues, *_ = self.library.graph(state)
            return self._matches(group, selection, records, links, issues)

    def handle(self, request, group, run):
        action = request["action"]
        if action == "strain_catalog":
            return self.catalog()
        if action == "strain_directory":
            return {"strainDirectory": self.strain_directory()}
        selection = request.get("strainSelection") or {}
        if action == "strain_verify":
            return {"strainMatches": self.verify(group, selection)}
        if action == "strain_create":
            return {"createdLibraryID": self.create_strain(group, selection, run)}
        if action == "strain_add_plasmid":
            code = self.add_plasmid(request.get("values") or {})
            return {"createdLibraryID": code, **self.catalog()}
        raise ValueError("Unknown strain association action.")

    def choices(self, groups, payload):
        """Recheck finalized choices before preview and before setup save."""
        with self.library.storage() as (_, _, state):
            records, links, issues, *_ = self.library.graph(state)
            saved = {}
            for key, selection in payload.items():
                if key not in groups:
                    raise ValueError("A selected condition was removed. Review the current plate layout.")
                host = selection.get("host", "").strip()
                if selection.get("noStrain"):
                    saved[key] = {"noStrain": True, **({"host": host} if host else {})}
                    continue
                if strain := selection.get("strainID"):
                    if selection.get("direct") is True:
                        record = records.get(catalog_id(strain).casefold())
                        if record is None or record["kind"] != "strain":
                            raise ValueError(f"{strain} is no longer in the Library. Choose another strain.")
                        saved[key] = {"strainID": record["id"], "direct": True,
                                      "host": record["fields"].get("Host Strain", "")}
                        continue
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
            ids = records.keys() | set(state.get("deletedRecords", ()))
            latest = max((int(key[4:-1]) for key in ids if re.fullmatch(r"saqm\d+u", key)), default=0)
        code = f"sAQM{latest + 1:03d}U"
        self.library.handle({"action": "create_table", "kind": "strain", "revision": revision,
                             "fields": {"Strain Code": code, "Host Strain": host,
                                        "Plasmid(s)": ", ".join(sorted(plasmids)),
                                        "Notes": f"Unsaved strain registered during Plate Layout setup for {run}."}})
        return code


@contextmanager
def association_lock(run_path):
    with (run_path / ".strain_associations.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def read_association_document(run_path):
    sidecar = run_path / ASSOCIATIONS_FILE
    if not sidecar.is_file():
        return None
    document = json.loads(sidecar.read_text(encoding="utf-8"))
    if (not isinstance(document, dict) or document.get("schema") != 1 or document.get("run") != run_path.name
            or not isinstance(document.get("groups"), list)
            or any(not isinstance(group, dict) for group in document["groups"])):
        raise ValueError("The strain associations belong to a different run or format.")
    return document


def association_sources_current(run_path, document):
    for filename, key in ASSOCIATION_SOURCES.items():
        source = run_path / filename
        if not source.is_file() or sha256(source.read_bytes()).hexdigest() != document.get(key):
            return False
    return True


def build_association_snapshot(run_path):
    document = read_association_document(run_path)
    if document is None or not association_sources_current(run_path, document):
        return None
    layout = layout_condition_groups(run_path / "plate_layout.csv", include_legacy=True)
    return document, _well_conditions(layout)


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


def _well_coordinates(group):
    return {(plate["plate"], well) for plate in group["wells"] for well in plate["wells"]}


def _well_conditions(groups):
    return {(plate["plate"], well): (group["condition"], plate["role"], plate["sheet"])
            for _, group in groups for plate in group["wells"] for well in plate["wells"]}


def _subset(group, coordinates):
    plates = []
    for plate in group["wells"]:
        if wells := [well for well in plate["wells"] if (plate["plate"], well) in coordinates]:
            plates.append({**plate, "wells": wells})
    return {**group, "wells": plates} if plates else None


def _association_group(group, choice, evidence):
    updated = {key: value for key, value in group.items()
               if key not in {"reason", "candidateStrainID", "strainID", "assignment", "host"}}
    if host := choice.get("host", "").strip():
        updated["host"] = host
    condition = group["condition"]
    if strain := choice.get("strainID"):
        updated.update(status="linked", evidence=evidence, strainID=strain, assignment=choice)
    elif choice.get("noStrain") or (condition.get("condition", "").casefold() == "blank"
                                   and not condition.get("reporter")):
        updated.update(status="noStrain", evidence=evidence)
    else:
        updated.update(status="needsReview", evidence="", reason="Verify the strain for this condition.")
    return updated


def write_associations(run_path, assignments, *, snapshot=None, changed=()):
    buckets = layout_condition_groups(run_path / "plate_layout.csv", include_legacy=True)
    if set(assignments) - {key for key, _ in buckets}:
        raise ValueError("Saved Plate Setup did not contain every associated condition.")
    previous = {}
    groups = []
    covered = set()
    if snapshot is not None:
        previous, old_wells = snapshot
        new_wells = _well_conditions(buckets)
        same = {well for well, detail in new_wells.items()
                if detail == old_wells.get(well) and pair_id(detail[0]) not in changed}
        for group in previous["groups"]:
            # A renamed or edited layout may keep only a subset of a reviewed group's wells.
            if saved := _subset(group, same - covered):
                covered.update(_well_coordinates(saved))
                if previous.get("run") != run_path.name and saved["status"] == "linked":
                    saved["evidence"] = f"Cloned from {previous['run']}. {saved.get('evidence', '')}".strip()
                groups.append(saved)
    next_id = max((int(group["id"]) for group in groups if group["id"].isdigit()), default=0) + 1
    for key, group in buckets:
        group = _subset(group, _well_coordinates(group) - covered)
        if group is None:
            continue
        choice = assignments.get(key, {})
        group["id"] = str(next_id)
        next_id += 1
        evidence = "Selected from the Library during Plate Layout setup." if choice.get("direct") else (
            "Verified during Plate Layout setup." if choice else "")
        groups.append(_association_group(group, choice, evidence))
    document = {**previous, "groups": groups, "setupAssignments": assignments}
    if previous.get("run") != run_path.name:
        document.pop("reviewSource", None)
    store_associations(run_path, document)


def store_associations(run_path, document):
    document = {**document, "schema": 1, "run": run_path.name,
                **{key: sha256((run_path / filename).read_bytes()).hexdigest()
                   for filename, key in ASSOCIATION_SOURCES.items()}}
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


def association_revision(run_path):
    return ":".join(sha256(path.read_bytes()).hexdigest() if path.is_file() else ""
                    for path in (run_path / name for name in (*ASSOCIATION_SOURCES, ASSOCIATIONS_FILE)))


def review_association_group(group, choice):
    evidence = "Selected from the Library in Experiment Record." if choice.get("direct") else "Reviewed in Experiment Record."
    return {**_association_group(group, choice, evidence),
            "reviewStatus": "Reviewed in Experiment Record"}
