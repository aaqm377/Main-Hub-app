"""Local Library Hub storage, import review, and Excel-compatible export."""

from contextlib import closing, contextmanager
import csv
from datetime import datetime
from hashlib import sha256
import io
import json
from pathlib import Path
import re
import sqlite3
from uuid import uuid4

from functions.main_hub.plasmid_browser import discover_plasmid_maps
from library_catalog import CATALOGS, CODE, RELATIONSHIPS, build_graph, catalog_id, make_entity, read_workbook, roadmap


def export_cells(fields, columns):
    def excel_value(value):
        if value.startswith(("=", "+", "-", "@", "\t", "\r")) and not re.fullmatch(r"-\d+(\.\d+)?", value):
            return "'" + value
        return value
    return [excel_value(fields.get(column, "")) for column in columns]


class LibrarySession:
    def __init__(self, workspace: Path, *, maps=discover_plasmid_maps):
        self.workspace = workspace.resolve()
        self.path = self.workspace / ".main_hub_library" / "library.sqlite3"
        self.maps = maps
        self.reviewed_import = None

    @contextmanager
    def storage(self, *, write=False):
        self.path.parent.mkdir(exist_ok=True)
        with closing(sqlite3.connect(self.path, timeout=10)) as database:
            database.execute("""CREATE TABLE IF NOT EXISTS library
                (key INTEGER PRIMARY KEY CHECK(key = 1), revision INTEGER NOT NULL, contents TEXT NOT NULL)""")
            if write:
                database.execute("BEGIN IMMEDIATE")
            with database:
                row = database.execute("SELECT revision, contents FROM library WHERE key = 1").fetchone()
                if row:
                    yield database, row[0], json.loads(row[1])
                else:
                    yield database, 0, {"imported": {}, "local": {}, "lastImport": None}

    @staticmethod
    def save(database, revision, state):
        database.execute("""INSERT INTO library(key, revision, contents) VALUES (1, ?, ?)
            ON CONFLICT(key) DO UPDATE SET revision = excluded.revision, contents = excluded.contents""",
            (revision + 1, json.dumps(state, ensure_ascii=False)))

    def graph(self, state):
        map_error = None
        try:
            maps = self.maps()
        except (OSError, ValueError):
            # Inventory and workbook links remain available without the diagram checkout.
            maps = ()
            map_error = "The Plasmid Map Index is unavailable."
        records, links, issues, diagrams = build_graph(state["imported"], state["local"], maps)
        return records, links, issues, diagrams, map_error

    @staticmethod
    def schema(kind):
        spec = CATALOGS[kind]
        return {"id": kind, "label": spec.title, "fields": spec.fields, "idField": spec.id_field}

    def handle(self, request):
        action = request["action"]
        if action == "review_import":
            return {"importReview": self.review_import(request["path"])}
        if action == "import":
            return self.apply_import(request.get("token"))
        if action in {"save", "link"}:
            return self.edit(request)

        with self.storage() as (_, revision, state):
            records, links, issues, diagrams, map_error = self.graph(state)
            if action == "catalog":
                items = []
                for key, record in records.items():
                    fields = record["fields"]
                    items.append({
                        "id": key, "code": record["id"], "kind": record["kind"], "title": record["title"],
                        "search": " ".join(filter(None, (fields.get("Description"), fields.get("Project Code"),
                                                         fields.get("Type"), fields.get("Host Strain")))),
                        "issueCount": len(issues[key]), "hasDiagram": key in diagrams,
                    })
                items.sort(key=lambda item: (list(CATALOGS).index(item["kind"]), item["id"]))
                source = self.workspace.parent / "freezer_strain_list.xlsx"
                return {"items": items, "schemas": [self.schema(kind) for kind in CATALOGS],
                        "revision": revision, "lastImport": state["lastImport"], "mapWarning": map_error,
                        "suggestedWorkbook": str(source) if source.is_file() else None}
            key = request["id"]
            if key not in records:
                raise ValueError("This library record is no longer available.")
            if action == "detail":
                record = records[key]
                upstream, downstream, related = roadmap(key, records, links)
                relation_options = [{"id": rule.key, "label": rule.label,
                                     "field": rule.field, "allowed": rule.allowed}
                                    for rule in RELATIONSHIPS if rule.kind == record["kind"]]
                spec = CATALOGS[record["kind"]]
                names = dict.fromkeys((*spec.fields, *record["fields"]))
                fields = [{"id": name, "value": record["fields"].get(name, "")}
                          for name in names if not name.startswith("Column ") or record["fields"].get(name)]
                return {"detail": {"id": key, "code": record["id"], "kind": record["kind"], "title": record["title"],
                                   "fields": fields, "origin": " · ".join(dict.fromkeys(filter(None, (
                                       record["origin"], record.get("sourceOrigin"))))), "sheet": record["sheet"],
                                   "row": record["row"], "issues": issues[key], "diagram": diagrams.get(key),
                                   "relations": relation_options, "upstream": upstream,
                                   "downstream": downstream, "related": related, "revision": revision,
                                   "editable": bool(record["kind"] == "stock" or record["fields"].get(spec.id_field))}}
            if action == "export":
                return {"export": self.export(key, records, links, request.get("includeSheet", False))}
        raise ValueError("Unknown Library Hub action.")

    def review_import(self, value):
        path = Path(value).resolve()
        if path.suffix.lower() != ".xlsx" or not path.is_file():
            raise ValueError("Choose an Excel .xlsx workbook.")
        self.reviewed_import = None
        fingerprint = sha256(path.read_bytes()).hexdigest()
        imported, notices = read_workbook(path)
        if fingerprint != sha256(path.read_bytes()).hexdigest():
            raise ValueError("The workbook changed during review. Open it again.")
        with self.storage() as (_, revision, state):
            previous = state["imported"]
            new = sum(key not in previous for key in imported)
            updated = sum(key in previous and previous[key] != record for key, record in imported.items())
            local = sum(key in state["local"] for key in imported)
        token = uuid4().hex
        self.reviewed_import = (token, path, fingerprint, revision, imported)
        return {"token": token, "filename": path.name, "newRecords": new, "updatedRecords": updated,
                "keptLocalEdits": local, "unchanged": len(imported) - new - updated, "notices": notices}

    def apply_import(self, token):
        review = self.reviewed_import
        if not review or review[0] != token:
            raise ValueError("Review the workbook import before applying it.")
        _, path, fingerprint, expected, imported = review
        if sha256(path.read_bytes()).hexdigest() != fingerprint:
            raise ValueError("The workbook changed on disk. Review the import again.")
        with self.storage(write=True) as (database, revision, state):
            if revision != expected:
                raise ValueError("The library changed. Review the import again.")
            state["imported"].update(imported)
            state["lastImport"] = {"name": path.name, "date": datetime.now().astimezone().isoformat(timespec="minutes"),
                                   "records": len(imported)}
            self.save(database, revision, state)
        self.reviewed_import = None
        return {"message": f"Imported {len(imported)} catalog records."}

    def edit(self, request):
        with self.storage(write=True) as (database, revision, state):
            if request["revision"] != revision:
                raise ValueError("The library changed. Refresh the record before saving.")
            records, links, *_ = self.graph(state)
            previous = records.get(request.get("id"))
            if request["action"] == "link":
                if previous is None:
                    raise ValueError("Select a record before creating a link.")
                record = self.link(request, previous, records, links)
            else:
                if request.get("id") and previous is None:
                    raise ValueError("This record is no longer available.")
                kind = request["kind"]
                if previous and kind != previous["kind"]:
                    raise ValueError("An existing record's category cannot change.")
                record = make_entity(kind, request["fields"])
            key = record["id"].casefold()
            if previous and key != previous["id"].casefold():
                raise ValueError("An existing record's ID or stock position cannot change.")
            if previous is None and key in records:
                raise ValueError(f"{record['id']} already exists. Open its existing record to edit it.")
            if previous:
                record["sheet"] = previous["sheet"]
                record["row"] = previous["row"]
                record["sourceOrigin"] = previous.get("sourceOrigin", previous["origin"])
            state["local"][key] = record
            self.save(database, revision, state)
        return {"selectedID": key, "message": f"Saved {record['id']}."}

    @staticmethod
    def link(request, owner, records, links):
        rule = next((rule for rule in RELATIONSHIPS
                     if rule.kind == owner["kind"] and rule.key == request["relation"]), None)
        peer = records.get(request["relatedID"])
        if rule is None or peer is None or peer["kind"] not in rule.allowed:
            raise ValueError("Choose a record of the appropriate category for this relationship.")
        if owner["id"] == peer["id"]:
            raise ValueError("A record cannot link to itself.")
        owner_key, peer_key = owner["id"].casefold(), peer["id"].casefold()
        source, target = (owner_key, peer_key) if rule.reverse else (peer_key, owner_key)
        if any(link["source"] == source and link["target"] == target and link["label"] == rule.label for link in links):
            raise ValueError("This relationship is already recorded.")
        if rule.lineage:
            _, descendants, _ = roadmap(target, records, links)
            if any(link["target"] == source for tier in descendants for link in tier["links"]):
                raise ValueError("This link would create a circular lineage.")
        fields = dict(owner["fields"])
        original = fields.get(rule.field, "")
        if original and not rule.multiple:
            raise ValueError(f"{rule.field} already has a value. Use Edit Record to replace it.")
        value = peer["id"]
        if rule.field == "Fragment Numbers (PCR)":
            value = peer["fields"].get("Fragment Number") or value
        fields[rule.field] = ", ".join(filter(None, (original, value)))
        return make_entity(owner["kind"], fields)

    @staticmethod
    def export_row(key, records, links):
        record = records[key]
        spec = CATALOGS[record["kind"]]
        fields = record["fields"]
        if record["kind"] == "plasmid":
            assemblies = {link["source"] for link in links
                          if link["target"] == key and link["label"] == "Registered plasmid"}
            if len(assemblies) == 1:
                parent = records[next(iter(assemblies))]
                return CATALOGS["assembly"], {**parent["fields"], "Plasmid Code": record["id"],
                                               "Plasmid Name": record["title"]}
            if len(assemblies) > 1:
                raise ValueError("This plasmid has more than one source assembly. Export the relevant assembly.")
            spec = CATALOGS["stock"]
            return spec, {"Plasmid": record["id"], "Date": fields.get("Date", ""), "Notes": fields.get("Notes", "")}
        return spec, fields

    def export(self, key, records, links, include_sheet):
        spec, fields = self.export_row(key, records, links)
        rows = [fields]
        if include_sheet:
            # Category export uses the native workbook rows, avoiding duplicates from derived plasmids.
            keys = (spec.id_field,) if spec.id_field else ("Box", "Position")
            def identity(row):
                return tuple(row.get(name, "") for name in keys)
            by_key = {identity(record["fields"]): record["fields"] for record in records.values()
                      if CATALOGS[record["kind"]] == spec and (record["sheet"] or record["origin"] == "Library Hub")}
            by_key[identity(fields)] = fields
            rows = list(by_key.values())
        extras = dict.fromkeys(name for row in rows for name, value in row.items()
                               if name not in spec.fields and value)
        columns = (*spec.fields, *extras)
        csv_text, tsv_text = io.StringIO(), io.StringIO()
        writer = csv.writer(csv_text)
        writer.writerow(columns)
        writer.writerows(export_cells(row, columns) for row in rows)
        csv.writer(tsv_text, delimiter="\t").writerow(export_cells(fields, columns))
        filename = re.sub(r"[^\w.-]+", "-", spec.sheet if include_sheet else records[key]["id"]).strip("-")
        return {"csv": csv_text.getvalue(), "tsv": tsv_text.getvalue().rstrip("\r\n"),
                "sheet": spec.sheet, "filename": f"{filename}.csv", "rowCount": len(rows)}
