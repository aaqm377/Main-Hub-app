"""Workbook-backed Library Hub schema and lineage resolution."""

from collections import defaultdict, deque
from dataclasses import dataclass
from datetime import date, datetime
from pathlib import Path
import re

from openpyxl import load_workbook


@dataclass(frozen=True)
class Catalog:
    title: str
    sheet: str | None
    id_field: str
    fields: tuple[str, ...]
    title_field: str = ""


OLIGO_SEQUENCE = "Sequence (5' to 3')"
OLIGO_SEQUENCE_PARTS = ("Overhang Sequence", "Annealing Sequence")
LEGACY_OLIGO_BINDING = "Binding Sequence"


def normalize_oligo_parts(fields):
    overhang, annealing = OLIGO_SEQUENCE_PARTS
    fields = dict(fields)
    legacy = fields.pop(LEGACY_OLIGO_BINDING, None)
    if legacy is not None and annealing not in fields:
        fields[annealing] = legacy
    if overhang in fields:
        fields[overhang] = fields[overhang].upper()
    if annealing in fields:
        fields[annealing] = fields[annealing].lower()
    return fields


def oligo_sequence(fields):
    """Return the composed display value and its annealing suffix, when available."""
    overhang, annealing = (fields.get(part, "") for part in OLIGO_SEQUENCE_PARTS)
    original = fields.get(OLIGO_SEQUENCE, "")
    # A legacy full value may still have an unentered overhang.
    if not annealing or (not overhang and original and original.casefold() != annealing.casefold()):
        return original, None
    return overhang + annealing, annealing


def display_fields(record):
    fields = record["fields"]
    if record["kind"] != "oligo":
        return fields, None
    sequence, suffix = oligo_sequence(fields)
    return {**fields, OLIGO_SEQUENCE: sequence}, suffix


CATALOGS = {
    "oligo": Catalog("Oligo-Primers", "Oligo-Primers Catalog", "Oligo Code",
                     ("Box", "Position", "Oligo Code", *OLIGO_SEQUENCE_PARTS, OLIGO_SEQUENCE, "Scale", "Purification",
                      "Type", "Source", "Benchling Name", "Project Code", "Description",
                      "Assembly Type", "Cut Site", "Concentration", "Date Ordered", "Notes"), "Benchling Name"),
    "pcr": Catalog("PCR Fragments", "PCR Catalog", "Fragment Code",
                   ("Location", "Fragment Code", "Fragment Number", "Template", "F-Primer", "R-Primer",
                    "Primers (F, R)", "Fragment Type", "Restriction Sites", "Polymerase", "Buffer", "Tm",
                    "Expected Length", "Extension Time (s)", "Reaction Volume (uL)",
                    "Final Concentration (ng/µL)", "Date", "Notes"), "Location"),
    "assembly": Catalog("Assemblies", "Assembly Catalog", "Assembly Code",
                        ("Assembly Code", "Plasmid Code", "Plasmid Name", "Number of Fragments",
                         "Fragment Numbers (PCR)", "Type", "Resistance", "Project Code", "Date", "Notes"),
                        "Plasmid Name"),
    "plasmid": Catalog("Plasmids", None, "Plasmid Code",
                       ("Plasmid Code", "Plasmid Name", "Source assembly", "Date", "Notes"), "Plasmid Name"),
    "strain": Catalog("Strains", "-80C Strain Catalog", "Strain Code",
                      ("Box", "Position", "Strain Code", "Plasmid(s)", "Host Strain", "Resistance",
                       "Source (box - position)", "Date", "Benchling", "Notes"), "Host Strain"),
    "colony": Catalog("Colony PCRs", "Colony PCR catalog", "Colony PCR Code",
                      ("Colony PCR Code", "Assembly", "F-Primer", "R-Primer", "Number of Colonies",
                       "Polymerase", "Buffer", "Tm", "Expected Length", "Extension Time (s)",
                       "Reaction Volume (uL)", "Date", "Notes"), "Assembly"),
    "project": Catalog("Projects", "Project Catalog", "Project Code",
                       ("Project Code", "Project Name", "Notes"), "Project Name"),
}

CODE = re.compile(
    r"\b(?P<prefix>proj|[ofapsc])AQM\s*(?P<number>\d{3}(?P<status>[EU])|\d+(?:\.\d+)?|00[A-Z])\b",
    re.I,
)
EXPECTED_PREFIX = dict(oligo="o", pcr="f", assembly="a", plasmid="p", strain="s", colony="c", project="proj")
STATUS_PREFIX = {"E": "p", "U": "s"}


def cell_text(value):
    if value is None:
        return ""
    if isinstance(value, datetime) and value.time() == datetime.min.time():
        return value.date().isoformat()
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    if isinstance(value, float):
        return format(value, ".15g")
    return str(value).strip()


def catalog_id(value):
    value = cell_text(value)
    match = CODE.fullmatch(value)
    if match is None:
        return value
    prefix = match["prefix"].lower()
    number, dot, revision = match["number"].partition(".")
    number = f"{int(number):03}" if number.isdigit() else number.upper()
    return f"{prefix}AQM{number}{dot}{revision}"


def plasmid_display_name(record):
    code = record["id"]
    name = record["title"]
    if not code.startswith("pAQM") or CODE.fullmatch(code) is None:
        return name
    label = f"({code})"
    tag = re.escape(label)
    name = re.sub(rf"^{tag}(?:\s+|$)|\s+{tag}$", "", name, flags=re.IGNORECASE).strip()
    return f"{label} {name}" if name and name.casefold() != code.casefold() else label


def is_unsaved_strain(identifier):
    match = CODE.fullmatch(identifier)
    return bool(match and match["prefix"].lower() == "s" and (match["status"] or "").upper() == "U")


def make_entity(kind, fields, *, origin="Library Hub", row=None, sheet=None):
    catalog = CATALOGS.get(kind)
    if catalog is None:
        raise ValueError("Choose a supported Library Hub category.")
    fields = {key: cell_text(value) for key, value in fields.items()}
    if kind == "oligo":
        fields = normalize_oligo_parts(fields)
    identifier = catalog_id(fields.get(catalog.id_field))
    match = CODE.fullmatch(identifier)
    status = (match["status"] or "").upper() if match else ""
    if not identifier or ((kind != "oligo" or match) and
                          (match is None or match["prefix"].lower() != EXPECTED_PREFIX[kind]
                           or (status and STATUS_PREFIX[status] != EXPECTED_PREFIX[kind]))):
        raise ValueError(f"Enter a valid {catalog.id_field} for {catalog.title}.")
    if is_unsaved_strain(identifier) and (fields.get("Box") or fields.get("Position")):
        raise ValueError("Leave Box and Position blank for an unsaved strain.")
    fields[catalog.id_field] = identifier
    return {"id": identifier, "kind": kind, "title": fields.get(catalog.title_field) or identifier,
            "fields": fields, "origin": origin, "row": row, "sheet": sheet}


def workbook_catalogs(workbook):
    sheets = {sheet.casefold(): sheet for sheet in workbook.sheetnames}
    for kind, catalog in CATALOGS.items():
        if catalog.sheet is None or catalog.sheet.casefold() not in sheets:
            continue
        sheet = workbook[sheets[catalog.sheet.casefold()]]
        rows = iter(sheet.values)
        canonical = {name.casefold(): name for name in catalog.fields}
        if kind == "oligo":
            canonical[LEGACY_OLIGO_BINDING.casefold()] = LEGACY_OLIGO_BINDING
        headers = [canonical.get(cell_text(h).casefold(), cell_text(h)) for h in next(rows, ())]
        yield kind, sheet, headers, rows


def read_workbook_columns(path: Path):
    """Recover the catalog layout from the workbook's header rows alone."""
    workbook = load_workbook(path, read_only=True, data_only=True)
    try:
        return {kind: [name for name in headers if name]
                for kind, _, headers, _ in workbook_catalogs(workbook)
                if CATALOGS[kind].id_field in headers}
    finally:
        workbook.close()


def read_workbook(path: Path):
    """Read workbook values and coordinates, ignoring padded and placeholder rows."""
    workbook = load_workbook(path, read_only=True, data_only=True)
    records, notices = {}, []
    try:
        for kind, sheet, headers, rows in workbook_catalogs(workbook):
            catalog = CATALOGS[kind]
            if catalog.id_field not in headers:
                notices.append(f"{sheet.title} is missing the ID header.")
                continue
            for row, values in enumerate(rows, 2):
                fields = {header: cell_text(value) for header, value in zip(headers, values) if header}
                if not fields.get(catalog.id_field):
                    continue
                if kind == "project" and fields[catalog.id_field].lower() == "projaqm00x"                         and not (fields.get("Project Name") or fields.get("Notes")):
                    continue
                try:
                    record = make_entity(kind, fields, origin=path.name, row=row, sheet=sheet.title)
                except ValueError:
                    notices.append(f"{sheet.title} row {row} has an invalid identifier.")
                    continue
                key = record["id"].casefold()
                if key in records:
                    notices.append(f"{sheet.title} row {row} repeats {record['id']}. The first row is used.")
                else:
                    records[key] = record
    finally:
        workbook.close()
    if not records:
        raise ValueError("The workbook has no records from the supported freezer catalogs.")
    return records, notices


@dataclass(frozen=True)
class Relationship:
    kind: str
    field: str
    allowed: tuple[str, ...]
    label: str
    multiple: bool = False
    lineage: bool = False
    reverse: bool = False
    optional_text: bool = False

    @property
    def key(self):
        return f"{self.kind}:{self.field}"


RELATIONSHIPS = (
    Relationship("pcr", "F-Primer", ("oligo",), "Forward primer", lineage=True),
    Relationship("pcr", "R-Primer", ("oligo",), "Reverse primer", lineage=True),
    Relationship("pcr", "Template", ("plasmid", "assembly"), "PCR template", lineage=True),
    Relationship("assembly", "Fragment Numbers (PCR)", ("pcr",), "Assembly fragment", multiple=True, lineage=True),
    Relationship("assembly", "Plasmid Code", ("plasmid",), "Registered plasmid", lineage=True, reverse=True),
    Relationship("plasmid", "Source assembly", ("assembly",), "Registered plasmid", lineage=True),
    Relationship("strain", "Plasmid(s)", ("plasmid",), "Plasmid in strain", multiple=True, lineage=True),
    Relationship("colony", "Assembly", ("assembly",), "Colony PCR check"),
    Relationship("colony", "F-Primer", ("oligo",), "Forward primer"),
    Relationship("colony", "R-Primer", ("oligo",), "Reverse primer"),
    Relationship("oligo", "Source", ("assembly", "plasmid"), "Oligo source reference", multiple=True, optional_text=True),
    Relationship("oligo", "Project Code", ("project",), "Project"),
    Relationship("assembly", "Project Code", ("project",), "Project"),
)


def _comparison(text):
    return " ".join(text.casefold().split())


def build_graph(imported, local, maps, *, deleted=()):
    """Build stable records and explicit links, using exact IDs or unique names."""
    deleted = set(deleted)
    records = {key: record for key, record in {**imported, **local}.items() if key not in deleted}
    for key, record in records.items():
        if record["kind"] == "oligo":
            records[key] = {**record, "fields": normalize_oligo_parts(record["fields"])}
    # The plasmid code in an assembly row registers a plasmid.
    for record in list(records.values()):
        if record["kind"] != "assembly":
            continue
        code = record["fields"].get("Plasmid Code")
        if not code:
            continue
        try:
            plasmid = make_entity("plasmid", {"Plasmid Code": code, "Plasmid Name": record["title"]},
                                  origin=record["origin"], sheet=record["sheet"], row=record["row"])
        except ValueError:
            continue
        key = plasmid["id"].casefold()
        if key not in deleted:
            records.setdefault(key, plasmid)

    diagrams = {}
    for item in maps:
        identifier = catalog_id(item.identifier)
        match = CODE.fullmatch(identifier)
        if match and match["prefix"].lower() in {"a", "p"}:
            kind = "assembly" if match["prefix"].lower() == "a" else "plasmid"
            record = make_entity(kind, {CATALOGS[kind].id_field: identifier, "Plasmid Name": item.name},
                                 origin="Plasmid Map Index")
        else:
            # Unnumbered indexed plasmids still resolve by name and keep their SVG.
            kind = "assembly" if item.category == "Pending Assemblies" else "plasmid"
            record = {"id": identifier, "kind": kind, "title": item.name, "origin": "Plasmid Map Index",
                      "fields": {"Plasmid Name": item.name}, "sheet": None, "row": None}
        key = record["id"].casefold()
        if key in deleted:
            continue
        records.setdefault(key, record)
        diagrams[key] = {
            "id": str(item.path), "title": item.identifier, "group": item.category, "detail": item.name,
            "path": str(item.path), "links": [{"label": label, "path": str(path)} for label, path in item.resources],
        }

    aliases = defaultdict(set)
    for key, record in records.items():
        values = [record["id"]]
        if record["kind"] in {"plasmid", "assembly", "oligo", "project"}:
            values += [record["title"]]
        if record["kind"] == "pcr":
            values += [record["fields"].get("Fragment Number", "")]
        for value in filter(None, values):
            aliases[_comparison(value)].add(key)

    def matches_reference(reference, allowed):
        normalized = catalog_id(reference)
        key = normalized.casefold()
        if key in records and records[key]["kind"] in allowed:
            return {key}
        return {candidate for candidate in aliases.get(_comparison(normalized), ())
                if records[candidate]["kind"] in allowed}

    issues, links = defaultdict(list), {}
    by_kind = defaultdict(list)
    for rule in RELATIONSHIPS:
        by_kind[rule.kind].append(rule)
    for owner, record in records.items():
        for rule in by_kind[record["kind"]]:
            value = record["fields"].get(rule.field)
            if not value or (rule.field == "Plasmid(s)" and _comparison(value) == "none"):
                continue
            if matches_reference(value, rule.allowed):
                references = [value]
            else:
                tokens = re.split(r"[,;\n]|\s+\+\s+", value) if rule.multiple else [value]
                references = []
                for token in filter(None, (part.strip() for part in tokens)):
                    codes = list(dict.fromkeys(catalog_id(m.group()) for m in CODE.finditer(token)))
                    references.extend(codes or ([] if rule.optional_text else [token]))
            for reference in dict.fromkeys(references):
                matches = matches_reference(reference, rule.allowed)
                if len(matches) != 1:
                    issues[owner].append({
                        "field": rule.field, "reference": reference,
                        "reason": "More than one record matches" if matches else "No matching library record",
                    })
                    continue
                other = next(iter(matches))
                source, target = (owner, other) if rule.reverse else (other, owner)
                key = (source, target, rule.label)
                links.setdefault(key, {
                    "id": "\u001f".join(key), "source": source, "target": target,
                    "label": rule.label, "field": rule.field, "origin": record["origin"], "lineage": rule.lineage,
                })
    return records, list(links.values()), issues, diagrams


def roadmap(center, records, links):
    """Traverse both directions, grouping by distance and bounding cycles."""
    incoming, outgoing, related = defaultdict(list), defaultdict(list), []
    for link in links:
        if link["lineage"]:
            incoming[link["target"]].append(link)
            outgoing[link["source"]].append(link)
        elif center in (link["source"], link["target"]):
            related.append(link)

    def levels(adjacent, next_key):
        distance = {center: 0}
        queue = deque([center])
        tiers = defaultdict(list)
        visited_edges = set()
        while queue:
            current = queue.popleft()
            for link in adjacent[current]:
                if link["id"] in visited_edges:
                    continue
                visited_edges.add(link["id"])
                other = link[next_key]
                depth = distance[current] + 1
                tiers[depth].append(link)
                if other not in distance:
                    distance[other] = depth
                    queue.append(other)
        return [{"depth": depth, "links": tiers[depth]} for depth in sorted(tiers)]

    def present(link):
        return {**link, "sourceTitle": records[link["source"]]["id"], "targetTitle": records[link["target"]]["id"]}

    upstream = levels(incoming, "source")
    downstream = levels(outgoing, "target")
    for tier in upstream + downstream:
        tier["links"] = [present(link) for link in tier["links"]]
    return upstream, downstream, [present(link) for link in related]
