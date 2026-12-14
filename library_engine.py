"""Local Library Hub storage, import review, and Excel-compatible export."""

from contextlib import closing, contextmanager
import csv
from datetime import datetime
from hashlib import sha256
import io
import json
from math import isfinite
from pathlib import Path
import re
import sqlite3
from uuid import uuid4
from zipfile import BadZipFile

from openpyxl.utils.exceptions import InvalidFileException

from alphafold_results import read_alphafold_result

from functions.main_hub.plasmid_browser import discover_plasmid_maps
from genbank_viewer import (
    annotation_name, annotation_payload, current_sequence, read_genbank_document, restriction_sites,
    sequence_annotation, translation_annotation,
)
from library_catalog import (
    CATALOGS, CODE, LEGACY_OLIGO_BINDING, OLIGO_SEQUENCE, OLIGO_SEQUENCE_PARTS, RELATIONSHIPS,
    build_graph, catalog_id, cell_text, display_fields, make_entity, normalize_oligo_parts, plasmid_display_name,
    read_workbook, read_workbook_columns, roadmap,
)
from library_field_types import FIELD_TYPES, validate_table_value
from library_google import Authorization
from library_sync import LibrarySync
from library_workbook import export_workbook
from primer_tm import annealing_sequence, calculate_pair, fragment_profile
from reaction_tools import pcr_metadata, reaction_catalog, reaction_table


FRAGMENT_POLYMERASES = {"phusion": "Phusion or Phire", "superfi": "Platinum SuperFi", "taq": "DreamTaq"}


def export_cells(fields, columns):
    def excel_value(value):
        if value.startswith(("=", "+", "-", "@", "\t", "\r")) and not re.fullmatch(r"-\d+(\.\d+)?", value):
            return "'" + value
        return value
    return [excel_value(fields.get(column, "")) for column in columns]


def source_columns(kind, imported):
    headers = (name for record in imported.values() if record["kind"] == kind for name in record["fields"])
    return list(dict.fromkeys(OLIGO_SEQUENCE_PARTS[1] if kind == "oligo" and name == LEGACY_OLIGO_BINDING
                              else name for name in headers))


def visible_field(name, populated):
    return name in populated or not re.fullmatch(r"Column \d+", name, re.IGNORECASE)


def plasmid_source_assemblies(records, links):
    assemblies = {}
    for link in links:
        if link["label"] == "Registered plasmid":
            assemblies.setdefault(link["target"], set()).add(records[link["source"]]["id"])
    return {plasmid: ", ".join(sorted(parents)) for plasmid, parents in assemblies.items()}


def record_table_fields(record, source_assembly=None):
    values, suffix = display_fields(record)
    fields = {**values, CATALOGS[record["kind"]].id_field: record["id"]}
    if source_assembly and not fields.get("Source assembly"):
        fields["Source assembly"] = source_assembly
    return fields, suffix


def catalog_display_values(records, links, issues):
    plasmids = {key: plasmid_display_name(record) for key, record in records.items()
                if record["kind"] == "plasmid"}
    display = {key: {"Plasmid Name": name} for key, name in plasmids.items()}
    memberships = {}
    for link in links:
        if link["label"] == "Plasmid in strain":
            memberships.setdefault(link["target"], []).append(plasmids[link["source"]])
    for key, names in memberships.items():
        # Keep the workbook text visible until all references can be resolved.
        if not any(issue["field"] == "Plasmid(s)" for issue in issues[key]):
            display[key] = {"Plasmid(s)": "\n".join(names)}
    return display


class LibrarySession:
    def __init__(self, workspace: Path, *, maps=discover_plasmid_maps):
        self.workspace = workspace.resolve()
        self.path = self.workspace / ".main_hub_library" / "library.sqlite3"
        self.maps = maps
        self.reviewed_import = None
        self.sync = LibrarySync(self)
        self.google_auth = None

    @contextmanager
    def storage(self, *, write=False):
        self.path.parent.mkdir(exist_ok=True)
        with closing(sqlite3.connect(self.path, timeout=10)) as database:
            database.execute("""CREATE TABLE IF NOT EXISTS library
                (key INTEGER PRIMARY KEY CHECK(key = 1), revision INTEGER NOT NULL, contents TEXT NOT NULL)""")
            if write:
                database.execute("BEGIN IMMEDIATE")
            with database:
                revision, state = self.read_state(database)
                if any(record["kind"] == "stock" for name in ("imported", "local")
                       for record in state[name].values()):
                    if not write:
                        database.execute("BEGIN IMMEDIATE")
                        revision, state = self.read_state(database)
                    if self.remove_stocks(state):
                        self.save(database, revision, state)
                        revision += 1
                yield database, revision, state

    @staticmethod
    def read_state(database):
        row = database.execute("SELECT revision, contents FROM library WHERE key = 1").fetchone()
        return (row[0], json.loads(row[1])) if row else (0, {"imported": {}, "local": {}, "lastImport": None})

    @staticmethod
    def remove_stocks(state):
        removed = False
        for name in ("imported", "local"):
            records = state[name]
            keys = [key for key, record in records.items() if record["kind"] == "stock"]
            for key in keys:
                del records[key]
            removed = removed or bool(keys)
        return removed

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
        records, links, issues, diagrams = build_graph(
            state["imported"], state["local"], maps, deleted=state.get("deletedRecords", ()))
        return records, links, issues, diagrams, map_error

    @staticmethod
    def schema(kind):
        spec = CATALOGS[kind]
        return {"id": kind, "label": spec.title, "fields": spec.fields, "idField": spec.id_field}

    def workbook_template(self, state):
        last = state["lastImport"] or {}
        if path := last.get("path"):
            imported = Path(path)
            if imported.is_file():
                return imported
        bundled = self.workspace.parent / "freezer_strain_list.xlsx"
        return bundled if bundled.is_file() else None

    def column_order(self, state):
        saved = state.get("columnOrder", {})
        recovering = not saved and "sheetsSyncBaseline" in state
        headers = {}
        if recovering and (path := self.workbook_template(state)):
            try:
                headers = read_workbook_columns(path)
            except (OSError, ValueError, BadZipFile, InvalidFileException):
                pass  # The built-in catalog layout still restores the standard columns.
        ordered_records = sorted({**state["imported"], **state["local"]}.values(),
                                 key=lambda record: (record["row"] is None, record["row"] or 0, record["id"]))
        existing = {kind: {} for kind in CATALOGS}
        for record in ordered_records:
            existing[record["kind"]].update(dict.fromkeys(record["fields"]))
        order = {}
        for kind, spec in CATALOGS.items():
            source = source_columns(kind, state["imported"])
            if recovering:
                source = [*headers.get(kind, ()), *spec.fields, *source]
            names = (*saved.get(kind, source), *spec.fields, *existing[kind])
            order[kind] = list(dict.fromkeys(OLIGO_SEQUENCE_PARTS[1]
                                           if kind == "oligo" and name == LEGACY_OLIGO_BINDING else name
                                           for name in names))
        return order

    @staticmethod
    def prepare_sequence_annotations(database):
        database.execute("""CREATE TABLE IF NOT EXISTS sequence_annotations (
            sequence_key TEXT NOT NULL, feature TEXT NOT NULL, PRIMARY KEY (sequence_key, feature)
        )""")
        database.execute("""CREATE TABLE IF NOT EXISTS sequence_annotation_edits (
            sequence_key TEXT NOT NULL, annotation_key TEXT NOT NULL, label TEXT,
            PRIMARY KEY (sequence_key, annotation_key)
        )""")

    @staticmethod
    def sequence_features(database, record):
        key = record["sequenceKey"]
        edits = dict(database.execute(
            "SELECT annotation_key, label FROM sequence_annotation_edits WHERE sequence_key = ?", (key,)
        ))
        imported = [{**feature, "label": label}
                    for feature in record["features"]
                    if (label := edits.get(feature["annotationKey"], feature["label"])) is not None]
        saved = database.execute(
            "SELECT rowid, feature FROM sequence_annotations WHERE sequence_key = ? ORDER BY rowid", (key,)
        )
        return imported + [annotation_payload(-rowid, json.loads(feature)) for rowid, feature in saved]

    def edit_sequence_feature(self, record, request):
        identifier = request.get("annotationID")
        editing_key = request.get("annotationKey")
        if type(identifier) is not int or not editing_key:
            raise ValueError("Choose an annotation to edit.")
        label = (annotation_name(request.get("annotationName"))
                 if request["action"] == "genbank_rename_annotation" else None)
        key = record["sequenceKey"]
        with self.storage(write=True) as (database, _, _):
            self.prepare_sequence_annotations(database)
            if identifier >= 0:
                feature = next((feature for feature in record["features"] if feature["id"] == identifier), None)
                if not feature or feature["annotationKey"] != editing_key:
                    raise ValueError("The annotation has changed. Reopen the GenBank file.")
                edit = database.execute(
                    "SELECT label FROM sequence_annotation_edits WHERE sequence_key = ? AND annotation_key = ?",
                    (key, editing_key),
                ).fetchone()
                if edit == (None,):
                    raise ValueError("The annotation has already been deleted. Reopen the GenBank file.")
                database.execute("""INSERT INTO sequence_annotation_edits VALUES (?, ?, ?)
                    ON CONFLICT(sequence_key, annotation_key) DO UPDATE SET label = excluded.label""",
                    (key, editing_key, label))
                return {"genbankFeature": {**feature, "label": label}} if label is not None else {}

            target = (key, -identifier)
            current = database.execute(
                "SELECT feature FROM sequence_annotations WHERE sequence_key = ? AND rowid = ?", target
            ).fetchone()
            if not current or annotation_payload(identifier, json.loads(current[0]))["annotationKey"] != editing_key:
                raise ValueError("The annotation has changed. Reopen the GenBank file.")
            if label is None:
                database.execute("DELETE FROM sequence_annotations WHERE sequence_key = ? AND rowid = ?", target)
                return {}
            updated = {**json.loads(current[0]), "label": label}
            try:
                database.execute("UPDATE sequence_annotations SET feature = ? WHERE sequence_key = ? AND rowid = ?",
                                 (json.dumps(updated, ensure_ascii=False), *target))
            except sqlite3.IntegrityError as error:
                raise ValueError("An identical annotation already has that name.") from error
            return {"genbankFeature": annotation_payload(identifier, updated)}

    def save_sequence_feature(self, key, feature):
        with self.storage(write=True) as (database, _, _):
            self.prepare_sequence_annotations(database)
            find_row = "SELECT rowid FROM sequence_annotations WHERE sequence_key = ? AND feature = ?"
            values = (key, json.dumps(feature, ensure_ascii=False))
            row = database.execute(find_row, values).fetchone()
            if row is None and feature["type"] == "translation":
                # Keep the old annotation's ID when saving it with an explicit translation strand.
                qualifiers = {name: value for name, value in feature["qualifiers"].items()
                              if name != "translation_strand"}
                legacy = {**feature, "qualifiers": qualifiers}
                row = database.execute(find_row, (key, json.dumps(legacy, ensure_ascii=False))).fetchone()
                if row:
                    database.execute("UPDATE sequence_annotations SET feature = ? WHERE rowid = ?", (values[1], row[0]))
            if row is None:
                cursor = database.execute("INSERT INTO sequence_annotations VALUES (?, ?)", values)
                row = (cursor.lastrowid,)
            return annotation_payload(-row[0], feature)

    def attach_genbank_source(self, request):
        source = Path(request.get("path") or "").expanduser()
        if not source.is_absolute():
            raise ValueError("Choose a local GenBank file (.gb, .gbk, or .genbank).")
        source = source.resolve()
        read_genbank_document(source)
        key = catalog_id(request.get("id")).casefold()
        saved_path = source.relative_to(self.workspace) if source.is_relative_to(self.workspace) else source
        with self.storage(write=True) as (database, revision, state):
            if request.get("revision") != revision:
                raise ValueError("The library changed. Refresh the plasmid record before attaching a file.")
            records, *_ = self.graph(state)
            if records.get(key, {}).get("kind") != "plasmid":
                raise ValueError("Choose a saved plasmid record to attach the GenBank file.")
            sources = state.setdefault("genbankSources", {})
            if sources.get(key) != str(saved_path):
                sources[key] = str(saved_path)
                self.save(database, revision, state)
        return {"message": f"Attached {source.name}."}

    def handle(self, request):
        action = request["action"]
        if action == "alphafold_result":
            return read_alphafold_result(request["path"], request.get("modelRank"))
        if action == "sheets_auth_start":
            if self.google_auth:
                self.google_auth.close()
            self.google_auth = Authorization(request.get("oauthConfiguration") or "")
            return {"authorizationURL": self.google_auth.url()}
        if action == "sheets_auth_finish":
            if self.google_auth is None:
                raise ValueError("Start the Google connection again.")
            credentials = self.google_auth.finish()
            if credentials:
                self.google_auth.close()
                self.google_auth = None
            return {"googleCredentials": credentials}
        if action == "sheets_sync_review":
            return {"syncReview": self.sync.review(request.get("googleCredentials") or {})}
        if action == "sheets_sync_apply":
            message = self.sync.apply(request.get("token"), request.get("googleCredentials") or {},
                                      request.get("fields") or {})
            return {"message": message}
        if action == "genbank_attach_source":
            return self.attach_genbank_source(request)
        if action == "genbank_document":
            path = request.get("path") or ""
            with self.storage() as (database, _, state):
                records, links, *_ = self.graph(state)
                template = catalog_id(request.get("id")).casefold()
                document = read_genbank_document(path, template, records, links)
                self.prepare_sequence_annotations(database)
                for record in document["records"]:
                    record["features"] = self.sequence_features(database, record)
                return {"genbankDocument": document}
        if action in {"genbank_rename_annotation", "genbank_delete_annotation"}:
            record = current_sequence(request.get("path") or "", request.get("sequenceKey"))
            return self.edit_sequence_feature(record, request)
        if action in {"genbank_restrictions", "genbank_save_translation", "genbank_save_annotation"}:
            record = current_sequence(request.get("path") or "", request.get("sequenceKey"))
            if action == "genbank_restrictions":
                return {"genbankRestrictions": restriction_sites(record)}
            if action == "genbank_save_translation":
                feature = translation_annotation(record, request.get("translation") or {})
            else:
                feature = sequence_annotation(record, request.get("annotation") or {})
            return {"genbankFeature": self.save_sequence_feature(record["sequenceKey"], feature)}
        if action == "review_import":
            return {"importReview": self.review_import(request["path"])}
        if action == "import":
            return self.apply_import(request.get("token"))
        if action == "export_workbook":
            with self.storage() as (_, _, state):
                path = request.get("path")
                template = Path(path).expanduser().resolve() if path else self.workbook_template(state)
                if template is None or template.suffix.lower() != ".xlsx" or not template.is_file():
                    raise ValueError("Choose the freezer workbook template to export.")
                records = {**state["imported"], **state["local"]}
                return {"workbookExport": export_workbook(template, records)}
        if action in {"save", "link", "create_table"}:
            return self.edit(request)
        if action == "save_table":
            return self.edit_table(request)
        if action == "create_tm_fragment":
            return self.create_tm_fragment(request)
        if action == "reaction_table":
            return {"reactionTable": reaction_table(request.get("kind"), request.get("fields"),
                                                    request.get("insertCount", 1))}
        if action == "reaction_catalog":
            with self.storage() as (_, revision, state):
                return {"reactionCatalog": reaction_catalog({**state["imported"], **state["local"]}),
                        "revision": revision}
        if action == "save_pcr_protocol":
            return self.save_pcr_protocol(request)
        if action == "calculate_tm":
            payload = request["tm"]
            return {"tmResult": calculate_pair(payload.get("profile"), payload.get("forward"),
                                               payload.get("reverse"), payload.get("concentration"))}

        with self.storage() as (_, revision, state):
            records, links, issues, diagrams, map_error = self.graph(state)
            if action == "tm_catalog":
                ordered = sorted(records.items())
                return {"tmCatalog": {
                    "fragments": [{"id": key, "code": record["id"]}
                                  for key, record in ordered if record["kind"] == "pcr"],
                    "oligos": [{"code": record["id"],
                                "sequence": record["fields"].get(OLIGO_SEQUENCE_PARTS[1]) or None}
                               for _, record in ordered if record["kind"] == "oligo"],
                    "bufferChoices": FIELD_TYPES["pcr"]["Buffer"]["choices"],
                }}
            if action == "catalog":
                assemblies = plasmid_source_assemblies(records, links)
                display = catalog_display_values(records, links, issues)
                items = []
                for key, record in records.items():
                    fields, _ = record_table_fields(record, assemblies.get(key))
                    displayed = display.get(key, {})
                    items.append({
                        "id": key, "code": record["id"], "kind": record["kind"], "title": record["title"],
                        "displayTitle": displayed.get("Plasmid Name"),
                        "search": " ".join(value for value in (*fields.values(), *displayed.values()) if value),
                        "issueCount": len(issues[key]), "hasDiagram": key in diagrams,
                    })
                items.sort(key=lambda item: (list(CATALOGS).index(item["kind"]), item["id"]))
                source = self.workbook_template(state)
                return {"items": items, "schemas": [self.schema(kind) for kind in CATALOGS],
                        "revision": revision, "lastImport": state["lastImport"], "mapWarning": map_error,
                        "suggestedWorkbook": str(source) if source else None}
            if action == "table":
                kind = request.get("kind")
                order = self.column_order(state)
                display = catalog_display_values(records, links, issues)
                if kind:
                    return {"table": self.table(kind, records, links, order, display=display), "revision": revision}
                kinds = {record["kind"] for record in records.values()}
                return {"tables": [{"id": group, "table": self.table(group, records, links, order, display=display)}
                                   for group in CATALOGS if group in kinds], "revision": revision}
            key = request["id"]
            if key not in records:
                raise ValueError("This library record is no longer available.")
            if action == "tm_fragment":
                return {"tmFragment": self.fragment_for_tm(key, records, links, issues[key])}
            if action == "detail":
                record = records[key]
                genbank_path = state.get("genbankSources", {}).get(key) if record["kind"] == "plasmid" else None
                upstream, downstream, related = roadmap(key, records, links)
                relation_options = [{"id": rule.key, "label": rule.label,
                                     "field": rule.field, "allowed": rule.allowed}
                                    for rule in RELATIONSHIPS if rule.kind == record["kind"]]
                spec = CATALOGS[record["kind"]]
                values, suffix = display_fields(record)
                displayed = catalog_display_values(records, links, issues).get(key, {})
                names = dict.fromkeys((*spec.fields, *values))
                populated = {name for name, value in values.items() if value}
                fields = [{"id": name, "value": values.get(name, "")}
                          for name in names if visible_field(name, populated)]
                for field in fields:
                    if field["id"] in displayed:
                        field["displayValue"] = displayed[field["id"]]
                if record["kind"] == "oligo":
                    for field in fields:
                        if field["id"] == OLIGO_SEQUENCE:
                            field.update({"readOnly": True, "boldSuffix": suffix})
                        elif field["id"] == OLIGO_SEQUENCE_PARTS[1] and field["value"]:
                            field["boldSuffix"] = field["value"]
                return {"detail": {"id": key, "code": record["id"], "kind": record["kind"], "title": record["title"],
                                   "displayTitle": displayed.get("Plasmid Name"),
                                   "fields": fields, "origin": " · ".join(dict.fromkeys(filter(None, (
                                       record["origin"], record.get("sourceOrigin"))))), "sheet": record["sheet"],
                                   "row": record["row"], "issues": issues[key], "diagram": diagrams.get(key),
                                   "genbankPath": str(self.workspace / genbank_path) if genbank_path else None,
                                   "relations": relation_options, "upstream": upstream,
                                   "downstream": downstream, "related": related, "revision": revision,
                                   "editable": bool(record["fields"].get(spec.id_field))}}
            if action == "export":
                return {"export": self.export(key, records, links, state["imported"], request.get("includeSheet", False))}
        raise ValueError("Unknown Library Hub action.")

    @staticmethod
    def fragment_for_tm(key, records, links, issues):
        fragment = records[key]
        if fragment["kind"] != "pcr":
            raise ValueError("Choose a PCR Fragment.")
        fields = fragment["fields"]
        polymerase = fields.get("Polymerase", "")
        try:
            temperature = float(fields.get("Tm", ""))
        except ValueError:
            temperature = None
        result = {
            "code": fragment["id"], "polymerase": polymerase, "profile": fragment_profile(polymerase),
            "recordedTemperature": temperature if temperature is not None and isfinite(temperature) else None,
        }
        for field, direction in (("F-Primer", "forward"), ("R-Primer", "reverse")):
            primers = [records[link["source"]] for link in links if link["target"] == key and link["field"] == field]
            if len(primers) != 1 or any(issue["field"] == field for issue in issues):
                raise ValueError(f"{fragment['id']} needs one linked {direction} primer.")
            primer = primers[0]
            result[direction + "Code"] = primer["id"]
            annealing = primer["fields"].get(OLIGO_SEQUENCE_PARTS[1], "")
            result[direction] = annealing_sequence(annealing, primer["id"]).lower()
        return result

    def save_pcr_protocol(self, request):
        updates = pcr_metadata(request.get("kind"), request.get("fields"))
        with self.storage(write=True) as (database, revision, state):
            if request.get("revision") != revision:
                raise ValueError("The library changed. Reload the fragment before saving its PCR settings.")
            key = request.get("id")
            previous = state["local"].get(key) or state["imported"].get(key)
            if previous is None or previous["kind"] != "pcr":
                raise ValueError("Choose an existing PCR Fragment to update.")
            fields = previous["fields"]
            if any(fields.get(name) != value for name, value in updates.items()):
                record = make_entity("pcr", {**fields, **updates})
                self.keep_source(record, previous)
                state["local"][key] = record
                self.save(database, revision, state)
                revision += 1
        return {"selectedID": key, "message": f"Saved PCR settings for {previous['id']}.", "revision": revision}

    def create_tm_fragment(self, request):
        payload = request["tm"]
        profile = payload.get("profile")
        result = calculate_pair(profile, payload.get("forward"), payload.get("reverse"), payload.get("concentration"))
        temperature = result["runTemperature"]
        if temperature is None:
            raise ValueError("Choose a primer pair with a Tₘ gap of 5 °C or less.")

        draft = request.get("fields")
        editors = FIELD_TYPES["pcr"]
        fields = self.validated_table_fields(draft, ("F-Primer", "R-Primer", "Template", "Expected Length", "Buffer"),
                                             editors, "New PCR Fragment")
        if fields.get("Buffer") not in editors["Buffer"]["choices"]:
            raise ValueError("Choose a PCR buffer from the dropdown.")
        if length := fields.get("Expected Length"):
            if length == "--" or int(length) <= 0:
                raise ValueError("Enter a positive whole fragment length in base pairs.")
            bp = int(length)
            fields["Expected Length"] = str(bp)
            fields["Extension Time (s)"] = str(max(30, (3 * bp + 99) // 100))

        with self.storage(write=True) as (database, revision, state):
            records = {**state["imported"], **state["local"]}
            sites = {}
            for label, direction in (("F-Primer", "forward"), ("R-Primer", "reverse")):
                primer = records.get(catalog_id(fields.get(label)).casefold())
                if primer is None or primer["kind"] != "oligo":
                    raise ValueError(f"Select a saved oligo ID for the {direction} primer.")
                saved = normalize_oligo_parts(primer["fields"])
                annealing = saved.get(OLIGO_SEQUENCE_PARTS[1])
                if annealing_sequence(annealing, primer["id"]) != annealing_sequence(payload[direction], label):
                    raise ValueError(f"{primer['id']} changed. Reload its saved annealing sequence and recalculate.")
                fields[label] = primer["id"]
                for site in re.split(r"[,;\n]", saved.get("Cut Site", "")):
                    if site := site.strip():
                        sites.setdefault(site.casefold(), site)

            ids = records.keys() | set(state.get("deletedRecords", ()))
            numbers = (key[4:].partition(".")[0] for key in ids if key.startswith("faqm"))
            number = max((int(base) for base in numbers if base.isdecimal()), default=0) + 1
            code = f"fAQM{number:03d}"
            fields.update({
                "Fragment Code": code, "Fragment Number": str(number),
                "Primers (F, R)": f"{fields['F-Primer']}, {fields['R-Primer']}",
                "Restriction Sites": ", ".join(sites.values()), "Polymerase": FRAGMENT_POLYMERASES[profile],
                "Tm": f"{temperature:.1f}", "Notes": "2-step PCR" if result["runSetup"] == "twoStep" else "Standard PCR",
            })
            state["local"][code.casefold()] = make_entity("pcr", fields)
            self.save(database, revision, state)
        return {"selectedID": code.casefold(), "message": f"Created {code}."}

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
            imported = {key: record for key, record in imported.items() if key not in state.get("deletedRecords", ())}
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
            order = self.column_order(state)
            for kind in {record["kind"] for record in imported.values()}:
                order[kind] = list(dict.fromkeys((*source_columns(kind, imported), *order[kind])))
            state["columnOrder"] = order
            state["imported"].update(imported)
            state["lastImport"] = {"name": path.name, "path": str(path),
                                   "date": datetime.now().astimezone().isoformat(timespec="minutes"),
                                   "records": len(imported)}
            self.save(database, revision, state)
        self.reviewed_import = None
        return {"message": f"Imported {len(imported)} catalog records."}

    def edit(self, request):
        with self.storage(write=True) as (database, revision, state):
            if request["revision"] != revision:
                raise ValueError("The library changed. Refresh the record before saving.")
            records, links, *_ = self.graph(state)
            action = request["action"]
            previous = records.get(request.get("id")) if action != "create_table" else None
            if action == "link":
                if previous is None:
                    raise ValueError("Select a record before creating a link.")
                record = self.link(request, previous, records, links)
            elif action == "create_table":
                kind = request.get("kind")
                table = self.table(kind, records, links, self.column_order(state))
                fields = self.validated_table_fields(request.get("fields"), table["newRecordColumns"],
                                                     table["editors"], "New record")
                record = make_entity(kind, fields)
            else:
                if request.get("id") and previous is None:
                    raise ValueError("This record is no longer available.")
                kind = request["kind"]
                if previous and kind != previous["kind"]:
                    raise ValueError("An existing record's category cannot change.")
                fields = request["fields"]
                if (previous and kind == "oligo" and OLIGO_SEQUENCE not in fields
                        and OLIGO_SEQUENCE in previous["fields"]):
                    fields = {**fields, OLIGO_SEQUENCE: previous["fields"][OLIGO_SEQUENCE]}
                record = make_entity(kind, fields)
            key = record["id"].casefold()
            if previous and key != previous["id"].casefold():
                raise ValueError("An existing record's ID cannot change.")
            if previous is None and key in records:
                raise ValueError(f"{record['id']} already exists. Open its existing record to edit it.")
            if key in state.get("deletedRecords", ()):
                raise ValueError(f"{record['id']} was deleted from this Library. Choose a different ID.")
            if previous:
                self.keep_source(record, previous)
            state["local"][key] = record
            self.save(database, revision, state)
        return {"selectedID": key, "message": f"Saved {record['id']}."}

    @staticmethod
    def keep_source(record, previous):
        record["sheet"] = previous["sheet"]
        record["row"] = previous["row"]
        record["sourceOrigin"] = previous.get("sourceOrigin", previous["origin"])

    @staticmethod
    def validated_table_fields(patch, allowed, editors, label, existing=None):
        if (not isinstance(patch, dict) or not patch or not patch.keys() <= set(allowed)
                or not all(isinstance(value, str) for value in patch.values())):
            raise ValueError(f"{label} has changes to fields that cannot be edited in this table.")
        existing = existing or {}
        updates = {}
        for name, raw_value in patch.items():
            value = cell_text(raw_value)
            if existing.get(name, "") == value:
                continue
            try:
                normalized = validate_table_value(editors.get(name), value)
            except ValueError as error:
                raise ValueError(f"{label} · {name}. {error}") from None
            if normalized != existing.get(name, ""):
                updates[name] = normalized
        return updates

    def edit_table(self, request):
        kind = request.get("kind")
        spec = CATALOGS.get(kind)
        changes = request.get("changes", {})
        deleted = request.get("deletedRows", [])
        if (spec is None or not isinstance(changes, dict) or not isinstance(deleted, list)
                or not all(isinstance(key, str) for key in deleted) or not (changes or deleted)):
            raise ValueError("Choose a category table with changes to save.")
        deleted = set(deleted)

        with self.storage(write=True) as (database, revision, state):
            if request.get("revision") != revision:
                raise ValueError("The library changed. Refresh the table before editing again.")
            records, links, *_ = self.graph(state)
            table = self.table(kind, records, links, self.column_order(state))
            for key in deleted:
                if records.get(key, {}).get("kind") != kind:
                    raise ValueError(f"{key} is no longer available in this table.")
            pending = {}
            for key, patch in changes.items():
                if key in deleted:
                    continue
                previous = records.get(key)
                if previous is None or previous["kind"] != kind or not previous["fields"].get(spec.id_field):
                    raise ValueError(f"{key} is no longer editable in this table.")
                fields = previous["fields"]
                updates = self.validated_table_fields(patch, table["editableColumns"], table["editors"],
                                                      previous["id"], fields)
                if not updates:
                    continue
                record = make_entity(kind, {**fields, **updates})
                self.keep_source(record, previous)
                pending[key] = record

            if pending or deleted:
                state["local"].update(pending)
                if deleted:
                    for key in deleted:
                        state["local"].pop(key, None)
                        state["imported"].pop(key, None)
                        state.get("genbankSources", {}).pop(key, None)
                    state["deletedRecords"] = sorted(set(state.get("deletedRecords", ())) | deleted)
                self.save(database, revision, state)
        changes_message = f"Saved changes to {len(pending)} {'record' if len(pending) == 1 else 'records'}."
        if deleted:
            message = f"Deleted {len(deleted)} {'record' if len(deleted) == 1 else 'records'} from Main Hub."
            return {"message": f"{changes_message} {message}" if pending else message}
        return {"message": changes_message}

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
    def table(kind, records, links, order, *, display=None):
        spec = CATALOGS.get(kind)
        if spec is None:
            raise ValueError("Choose a supported Library Hub category.")
        ordered = sorted(((key, record) for key, record in records.items() if record["kind"] == kind),
                         key=lambda item: (item[1]["row"] is None, item[1]["row"] or 0, item[0]))
        assemblies = plasmid_source_assemblies(records, links) if kind == "plasmid" else {}
        fields, sequence_suffixes = {}, {}
        for key, record in ordered:
            fields[key], suffix = record_table_fields(record, assemblies.get(key))
            if suffix is not None:
                sequence_suffixes[key] = suffix
        populated = {name for row in fields.values() for name, value in row.items() if value}
        names = dict.fromkeys(order.get(kind, ()))
        names.update(dict.fromkeys(spec.fields))
        names.update(dict.fromkeys(name for row in fields.values() for name in row))
        columns = [name for name in names if visible_field(name, populated)]
        if kind == "oligo":
            columns = [name for name in columns if name not in OLIGO_SEQUENCE_PARTS]
            index = columns.index(OLIGO_SEQUENCE)
            columns[index:index] = OLIGO_SEQUENCE_PARTS
        known_editors = FIELD_TYPES.get(kind, {})
        editors = {name: known_editors[name] for name in columns if name in known_editors}
        formulas = {name for name, rule in editors.items() if rule["kind"] == "formula"}
        if kind == "oligo":
            formulas.add(OLIGO_SEQUENCE)
        read_only = formulas | {spec.id_field}
        if kind == "plasmid":
            read_only.add("Source assembly")
        display = display or {}
        return {"columns": columns, "editors": editors,
                "editableColumns": [name for name in columns if name not in read_only],
                "newRecordColumns": [name for name in columns if name == spec.id_field or name not in formulas],
                "rows": [{"id": key, "editable": bool(record["fields"].get(spec.id_field)),
                          **({"displayValues": display[key]} if key in display else {}),
                          **({"boldSequenceSuffix": sequence_suffixes[key]} if key in sequence_suffixes else {}),
                          "cells": [fields[key].get(column, "") for column in columns]}
                         for key, record in ordered]}

    @staticmethod
    def export_row(key, records, links):
        record = records[key]
        spec = CATALOGS[record["kind"]]
        fields, _ = display_fields(record)
        if record["kind"] == "plasmid":
            assemblies = {link["source"] for link in links
                          if link["target"] == key and link["label"] == "Registered plasmid"}
            if len(assemblies) == 1:
                parent = records[next(iter(assemblies))]
                return CATALOGS["assembly"], {**parent["fields"], "Plasmid Code": record["id"],
                                               "Plasmid Name": record["title"]}
            if len(assemblies) > 1:
                raise ValueError("This plasmid has more than one source assembly. Export the relevant assembly.")
            return spec, {**fields, spec.id_field: record["id"]}
        return spec, fields

    def export(self, key, records, links, imported, include_sheet):
        spec, fields = self.export_row(key, records, links)
        rows = [fields]
        if include_sheet:
            # Category export uses the native workbook rows, avoiding duplicates from derived plasmids.
            if spec.sheet is None:
                table = self.table("plasmid", records, links, {})
                rows = [dict(zip(table["columns"], row["cells"])) for row in table["rows"]]
            else:
                by_key = {record["id"]: display_fields(record)[0] for record in records.values()
                          if CATALOGS[record["kind"]] == spec and (record["sheet"] or record["origin"] == "Library Hub")}
                by_key[fields[spec.id_field]] = fields
                rows = list(by_key.values())
        extras = dict.fromkeys(name for row in rows for name, value in row.items()
                               if name not in spec.fields and value)
        columns = (*spec.fields, *extras)
        csv_text, tsv_text = io.StringIO(), io.StringIO()
        writer = csv.writer(csv_text)
        writer.writerow(columns)
        writer.writerows(export_cells(row, columns) for row in rows)
        clipboard_columns = columns
        if spec == CATALOGS["oligo"]:
            clipboard_columns = source_columns("oligo", imported) or [
                name for name in spec.fields if name not in OLIGO_SEQUENCE_PARTS
            ]
        csv.writer(tsv_text, delimiter="\t").writerow(export_cells(fields, clipboard_columns))
        sheet = spec.sheet or spec.title
        filename = re.sub(r"[^\w.-]+", "-", sheet if include_sheet else records[key]["id"]).strip("-")
        return {"csv": csv_text.getvalue(), "tsv": tsv_text.getvalue().rstrip("\r\n"),
                "sheet": sheet, "filename": f"{filename}.csv", "rowCount": len(rows)}
