"""Plan and apply ID-based merges between Library Records and the freezer sheet."""

from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from hashlib import sha256
import json
from math import isfinite
import re
from uuid import uuid4

from library_catalog import (
    CATALOGS, LEGACY_OLIGO_BINDING, OLIGO_SEQUENCE, OLIGO_SEQUENCE_PARTS,
    catalog_id, cell_text, is_unsaved_strain, make_entity, oligo_sequence,
)
from library_field_types import FIELD_TYPES, HIGH_GC_BUFFER, INTEGER, NUMBER
from library_google import GoogleSheets


SHEET_TITLES = {kind: spec.sheet or "Plasmids" for kind, spec in CATALOGS.items()}
KINDS = {title.casefold(): kind for kind, title in SHEET_TITLES.items()}
SOURCE = "Google Sheets · Freezer Strain List"
EPOCH = date(1899, 12, 30)
FORMULAS = {"pcr": {"Fragment Code", "Primers (F, R)"}, "colony": {"Extension Time (s)"}}


def grid_cell(cell):
    return cell.get("userEnteredValue", {})


def formula(cell):
    return "formulaValue" in grid_cell(cell)


def cell_value(kind, name, cell):
    value = cell.get("effectiveValue", grid_cell(cell))
    if "errorValue" in value:
        return ""
    if "numberValue" in value:
        number = value["numberValue"]
        fmt = cell.get("effectiveFormat", {}).get("numberFormat", {}).get("type")
        if fmt in ("DATE", "DATE_TIME") or FIELD_TYPES.get(kind, {}).get(name, {}).get("kind") == "date":
            try:
                if fmt == "DATE_TIME" and number % 1:
                    return (datetime.combine(EPOCH, datetime.min.time()) + timedelta(days=number)).isoformat()
                return (EPOCH + timedelta(days=number)).isoformat()
            except (OverflowError, ValueError):
                pass
        return cell_text(number)
    if "boolValue" in value:
        return "TRUE" if value["boolValue"] else "FALSE"
    return cell_text(value.get("stringValue"))


def value_key(kind, name, value):
    if FIELD_TYPES.get(kind, {}).get(name, {}).get("kind") in ("number", "integer"):
        if NUMBER.fullmatch(value) and isfinite(float(value)):
            return cell_text(float(value))
    if kind == "pcr" and name == "Buffer" and value.casefold() in ("gc buffer", "high gc buffer"):
        return HIGH_GC_BUFFER
    return value


def fingerprint(data):
    return sha256(json.dumps(data, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


@dataclass
class CatalogSheet:
    kind: str
    title: str
    id: int
    height: int
    width: int
    columns: dict = field(default_factory=dict)
    rows: dict = field(default_factory=dict)
    last_row: int = 0
    last_column: int = 0
    table: dict | None = None

    @classmethod
    def read(cls, sheet, kind):
        properties = sheet["properties"]
        grid = properties["gridProperties"]
        result = cls(kind, properties["title"], properties["sheetId"], grid["rowCount"], grid["columnCount"])
        spec = CATALOGS[kind]
        canonical = {name.casefold(): name for name in spec.fields}
        if kind == "oligo":
            canonical[LEGACY_OLIGO_BINDING.casefold()] = OLIGO_SEQUENCE_PARTS[1]
        for chunk in sheet.get("data", []):
            col_start = chunk.get("startColumn", 0)
            for row, item in enumerate(chunk.get("rowData", []), chunk.get("startRow", 0)):
                cells = {col: cell for col, cell in enumerate(item.get("values", []), col_start)
                         if grid_cell(cell) or cell.get("effectiveValue") or cell.get("textFormatRuns")}
                if cells:
                    result.rows.setdefault(row, {}).update(cells)

        for col, cell in sorted(result.rows.get(0, {}).items()):
            if header := cell_value(kind, "", cell):
                name = canonical.get(header.casefold(), header)
                if name in result.columns:
                    raise ValueError(f"{result.title} has more than one column named {name}. Review the headings.")
                result.columns[name] = col
        if spec.id_field not in result.columns:
            raise ValueError(f"{result.title} is missing its {spec.id_field} heading.")
        id_col = result.columns[spec.id_field]
        for table in sheet.get("tables", []):
            area = table["range"]
            if area.get("startRowIndex", 0) == 0 and area.get("startColumnIndex", 0) <= id_col < area["endColumnIndex"]:
                result.table = table
                break
        result.last_column = max((max(cells) + 1 for cells in result.rows.values()), default=0)
        result.last_row = max((row for row, cells in result.rows.items()
                               if any(grid_cell(cell) and not formula(cell) for cell in cells.values())), default=0)
        return result

    def records(self, notices):
        spec = CATALOGS[self.kind]
        for row, cells in sorted(self.rows.items()):
            if not row:
                continue
            fields = {name: cell_value(self.kind, name, cells.get(col, {}))
                      for name, col in self.columns.items()}
            if not fields[spec.id_field]:
                continue
            if (self.kind == "project" and fields[spec.id_field].casefold() == "projaqm00x"
                    and not (fields.get("Project Name") or fields.get("Notes"))):
                continue
            try:
                record = make_entity(self.kind, fields, origin=SOURCE, row=row + 1, sheet=self.title)
            except ValueError:
                notices.append(f"{self.title} row {row + 1} has an invalid ID and was left as entered.")
                continue
            self.last_row = max(self.last_row, row)
            yield record["id"].casefold(), record

    def cell(self, row, name):
        return self.rows.get(row, {}).get(self.columns.get(name), {})


def read_catalogs(snapshot):
    sheets, records, notices = {}, {}, []
    for tab in snapshot.get("sheets", []):
        kind = KINDS.get(tab["properties"]["title"].casefold())
        if kind is None:
            continue
        sheet = CatalogSheet.read(tab, kind)
        sheets[kind] = sheet
        for key, record in sheet.records(notices):
            if key in records:
                raise ValueError(f"{record['id']} appears more than once in Google Sheets. Resolve the duplicate before syncing.")
            records[key] = record
    return sheets, records, notices


def stored_records(state):
    return {**state["imported"], **state["local"]}


def merge_records(state, sheets, remote, choices=None):
    local = stored_records(state)
    baseline = state.get("sheetsSyncBaseline", {})
    merged, conflicts, notes = {}, [], []
    for key in sorted((local.keys() | remote.keys()) - set(state.get("deletedRecords", ()))):
        main, google = local.get(key), remote.get(key)
        source = google or main
        kind = source["kind"]
        if main and google and main["kind"] != kind:
            raise ValueError(f"{source['id']} is assigned to different catalogs. Correct the record category before syncing.")
        left, right = (main or {}).get("fields", {}), (google or {}).get("fields", {})
        original = baseline.get(key)
        if original is None and key in state["local"]:
            original = state["imported"].get(key, {}).get("fields", {})
        original = original or {}
        fields = {}
        composed = kind == "oligo" and any(oligo_sequence(values)[1] for values in (left, right))
        for name in sorted(left.keys() | right.keys()):
            if name == OLIGO_SEQUENCE and composed:
                continue
            a, b, old = (value_key(kind, name, values.get(name, "")) for values in (left, right, original))
            is_formula = google and formula(sheets[kind].cell(google["row"] - 1, name))
            if is_formula:
                value = b or a
                if b and a and a != b:
                    notes.append(f"{source['id']} · {name} uses the result of the Google Sheets formula.")
            elif not a or a == b or a == old:
                value = b or a
            elif not b or b == old:
                value = a
            else:
                conflict_id = str(len(conflicts))
                conflicts.append({"id": conflict_id, "record": source["id"], "field": name,
                                  "mainHub": a, "google": b})
                value = b if (choices or {}).get(conflict_id) == "google" else a
            fields[name] = value
        if composed:
            fallback = left.get(OLIGO_SEQUENCE) or right.get(OLIGO_SEQUENCE, "")
            overhang, annealing = (fields.get(name, "") for name in OLIGO_SEQUENCE_PARTS)
            fields[OLIGO_SEQUENCE] = overhang + annealing if annealing and (overhang or fallback.casefold() == annealing.casefold()) else fallback
        merged[key] = make_entity(kind, fields, origin=source["origin"],
                                  row=source.get("row"), sheet=source.get("sheet"))
    return merged, conflicts, notes


def grid_range(sheet, row, col, count=1):
    return {"sheetId": sheet.id, "startRowIndex": row, "endRowIndex": row + 1,
            "startColumnIndex": col, "endColumnIndex": col + count}


def copy_cells(sheet, source, target, col, count, paste_type):
    return {"copyPaste": {"source": grid_range(sheet, source, col, count),
                          "destination": grid_range(sheet, target, col, count),
                          "pasteType": paste_type}}


def update_cell(sheet, row, col, value, mask="userEnteredValue"):
    return {"updateCells": {"start": {"sheetId": sheet.id, "rowIndex": row, "columnIndex": col},
                            "rows": [{"values": [value]}], "fields": mask}}


def typed_value(kind, name, value, previous):
    editor = FIELD_TYPES.get(kind, {}).get(name, {}).get("kind")
    previous_value = grid_cell(previous)
    if editor == "date":
        try:
            if "T" in value:
                delta = datetime.fromisoformat(value) - datetime.combine(EPOCH, datetime.min.time())
                return {"numberValue": delta.total_seconds() / 86400}, "DATE_TIME"
            return {"numberValue": (date.fromisoformat(value) - EPOCH).days}, "DATE"
        except (ValueError, TypeError):
            pass
    numeric = ((editor == "integer" and INTEGER.fullmatch(value)) or
               ((editor == "number" or (not editor and "numberValue" in previous_value)) and NUMBER.fullmatch(value)))
    if numeric and isfinite(float(value)):
        return {"numberValue": float(value)}, None
    if "boolValue" in previous_value and value in ("TRUE", "FALSE"):
        return {"boolValue": value == "TRUE"}, None
    return {"stringValue": value}, None


def utf16_length(text):
    return len(text.encode("utf-16-le")) // 2


def has_annealing_format(cell, sequence, suffix):
    runs = cell.get("textFormatRuns", [])
    boundary = utf16_length(sequence[:-len(suffix)])
    # Sheets can omit the zero-valued index on the first rich-text run.
    formats = [(run.get("startIndex", 0), bool(run.get("format", {}).get("bold"))) for run in runs]
    if (boundary, True) not in formats:
        return False
    return all(bold == (index >= boundary) for index, bold in formats)


def column_label(index):
    result = ""
    while index >= 0:
        index, offset = divmod(index, 26)
        result = chr(65 + offset) + result
        index -= 1
    return result


def column_spans(columns):
    first = end = None
    for col in sorted(columns):
        if first is None:
            first = end = col
        elif col == end + 1:
            end = col
        else:
            yield first, end - first + 1
            first = end = col
    if first is not None:
        yield first, end - first + 1


def new_formula(sheet, row, name):
    ref = lambda column: f"{column_label(sheet.columns[column])}{row + 1}"
    if name == "Fragment Code":
        number = ref("Fragment Number")
        return f'="fAQM"&TEXT(INT({number}),"000")&IFERROR(REGEXEXTRACT(TO_TEXT({number}),"\\.[0-9]+$"),"")'
    if name == "Primers (F, R)":
        return f'=TEXTJOIN(", ",TRUE,{ref("F-Primer")},{ref("R-Primer")})'
    length = ref("Expected Length")
    return f'=IF(ISNUMBER({length}),CEILING(MAX(30,30*{length}/1000),1),"")'


def outgoing(sheets, remote, merged, snapshot):
    requests, pushed = [], set()
    used_ids = {tab["properties"]["sheetId"] for tab in snapshot.get("sheets", [])}
    for kind, title in SHEET_TITLES.items():
        entries = {key: record for key, record in merged.items()
                   if record["kind"] == kind and not is_unsaved_strain(record["id"])}
        if not entries:
            continue
        sheet = sheets.get(kind)
        new_sheet = sheet is None
        if new_sheet:
            if kind != "plasmid":
                raise ValueError(f"Google Sheets is missing {title}. Restore the catalog tab before syncing.")
            sheet_id = max(used_ids, default=0) + 1
            sheet = CatalogSheet(kind, title, sheet_id, 100, 26)
            requests.append({"addSheet": {"properties": {"sheetId": sheet.id, "title": title,
                             "gridProperties": {"rowCount": sheet.height, "columnCount": sheet.width,
                                                "frozenRowCount": 1}}}})
        spec = CATALOGS[kind]
        names = list(dict.fromkeys((*spec.fields, *(name for record in entries.values() for name in record["fields"]))))
        columns = {**sheet.columns}
        for name in names:
            if name in columns:
                continue
            if (new_sheet or (kind == "oligo" and name in OLIGO_SEQUENCE_PARTS)
                    or any(record["fields"].get(name) for record in entries.values())):
                columns[name] = sheet.last_column + len(columns) - len(sheet.columns)
        new_keys = entries.keys() - remote.keys()
        for dimension, count in (("ROWS", sheet.last_row + 1 + len(new_keys) - sheet.height),
                                 ("COLUMNS", max(columns.values()) + 1 - sheet.width)):
            if count > 0:
                requests.append({"appendDimension": {"sheetId": sheet.id, "dimension": dimension, "length": count}})
        if sheet.table:
            original = sheet.table["range"]
            area = dict(original)
            if new_keys:
                area["endRowIndex"] = max(area["endRowIndex"], sheet.last_row + 1 + len(new_keys))
            if columns.keys() != sheet.columns.keys() and area["endColumnIndex"] == sheet.last_column:
                area["endColumnIndex"] = max(columns.values()) + 1
            if area != original:
                requests.append({"updateTable": {
                    "table": {"tableId": sheet.table["tableId"], "range": area}, "fields": "range"}})
        for name in (field for field in columns if field not in sheet.columns):
            if sheet.columns:
                requests.append({"copyPaste": {
                    "source": grid_range(sheet, 0, max(sheet.columns.values())),
                    "destination": grid_range(sheet, 0, columns[name]), "pasteType": "PASTE_FORMAT"}})
            requests.append(update_cell(sheet, 0, columns[name], {"userEnteredValue": {"stringValue": name}}))
        sheet_plan = CatalogSheet(kind, title, sheet.id, sheet.height, sheet.width, columns)
        next_row = sheet.last_row + 1
        template = max((record["row"] - 1 for record in remote.values() if record["kind"] == kind), default=0)
        spans = tuple(column_spans(sheet.columns.values()))
        for key, record in entries.items():
            previous = remote.get(key)
            row = previous["row"] - 1 if previous else next_row
            fields = record["fields"]
            if not previous:
                next_row += 1
                if template:
                    # Format and validation are copied independently of values and formulas.
                    for paste_type in ("PASTE_FORMAT", "PASTE_DATA_VALIDATION"):
                        for col, count in spans:
                            requests.append(copy_cells(sheet, template, row, col, count, paste_type))
            if not previous and kind == "pcr":
                raw_number = record["id"][4:]
                if not NUMBER.fullmatch(raw_number):
                    raise ValueError(f"{record['id']} requires a numeric Fragment Number.")
                standard_number = cell_text(float(raw_number))
                if catalog_id("fAQM" + standard_number) != record["id"]:
                    raise ValueError(f"{record['id']} cannot be represented by the sheet's numeric Fragment Number.")
                if fields.get("Fragment Number") and value_key(kind, "Fragment Number", fields["Fragment Number"]) != standard_number:
                    raise ValueError(f"{record['id']} has a Fragment Number that does not match its ID.")
                fields = {**fields, "Fragment Number": standard_number}
            generated = FORMULAS.get(kind, set()) if not previous else set()
            required = {"Fragment Number", "F-Primer", "R-Primer"} if kind == "pcr" else {"Expected Length"}
            if generated and not (required | generated) <= columns.keys():
                raise ValueError(f"{title} is missing headings needed for the new row's formulas.")
            for name, col in columns.items():
                old = sheet.cell(row, name)
                if formula(old) and (previous or name not in generated):
                    continue
                if name in generated:
                    value = {"userEnteredValue": {"formulaValue": new_formula(sheet_plan, row, name)}}
                    requests.append(update_cell(sheet, row, col, value))
                    pushed.add(key)
                    continue
                value = fields.get(name)
                if not value:
                    continue
                suffix = oligo_sequence(fields)[1] if kind == "oligo" and name == OLIGO_SEQUENCE else None
                before = cell_value(kind, name, old)
                if name == spec.id_field:
                    same = catalog_id(before).casefold() == value.casefold()
                else:
                    same = value_key(kind, name, before) == value
                if same and (not suffix or has_annealing_format(old, value, suffix)):
                    continue
                formatting = old if previous else old or sheet.cell(template, name)
                raw, fmt = typed_value(kind, name, value, formatting)
                payload = {"userEnteredValue": raw}
                mask = "userEnteredValue"
                if fmt and formatting.get("effectiveFormat", {}).get("numberFormat", {}).get("type") not in ("DATE", "DATE_TIME"):
                    payload["userEnteredFormat"] = {"numberFormat": {"type": fmt}}
                    mask += ",userEnteredFormat.numberFormat"
                if suffix:
                    payload["textFormatRuns"] = [{"startIndex": utf16_length(value[:-len(suffix)]),
                                                  "format": {"bold": True}}]
                    mask += ",textFormatRuns"
                requests.append(update_cell(sheet, row, col, payload, mask))
                pushed.add(key)
    return requests, pushed


class LibrarySync:
    def __init__(self, library, *, client=None):
        self.library = library
        if client is None:
            config = library.path.parent / "google-spreadsheet-id"
            spreadsheet_id = config.read_text(encoding="utf-8").strip() if config.is_file() else ""
            client = lambda credentials: GoogleSheets(credentials, spreadsheet_id)
        self.client = client
        self.pending = None

    def review(self, credentials):
        self.pending = None
        snapshot = self.client(credentials).snapshot(KINDS)
        sheets, remote, notices = read_catalogs(snapshot)
        with self.library.storage() as (_, revision, state):
            merged, conflicts, formula_notes = merge_records(state, sheets, remote)
            _, push = outgoing(sheets, remote, merged, snapshot)
            pull = self.changed_locally(state, merged)
        token = uuid4().hex
        self.pending = (token, revision, fingerprint(snapshot))
        return {"token": token, "toMainHub": len(pull), "toGoogle": len(push),
                "conflicts": conflicts, "notices": notices + formula_notes}

    @staticmethod
    def changed_locally(state, merged):
        local = stored_records(state)
        return {key for key, record in merged.items()
                if key not in local or any(value and local[key]["fields"].get(name, "") != value
                                           for name, value in record["fields"].items())}

    def apply(self, token, credentials, choices):
        if not self.pending or self.pending[0] != token:
            raise ValueError("Review the Google Sheets sync again.")
        _, expected_revision, expected_snapshot = self.pending
        client = self.client(credentials)
        with self.library.storage(write=True) as (database, revision, state):
            if revision != expected_revision:
                raise ValueError("Library Records changed after review. Review again before syncing.")
            order = self.library.column_order(state)
            snapshot = client.snapshot(KINDS)
            if fingerprint(snapshot) != expected_snapshot:
                raise ValueError("The freezer sheet changed after review. Review again before syncing.")
            sheets, remote, _ = read_catalogs(snapshot)
            merged, conflicts, _ = merge_records(state, sheets, remote, choices)
            if set(choices) != {conflict["id"] for conflict in conflicts} or any(
                    choice not in ("mainHub", "google") for choice in choices.values()):
                raise ValueError("Choose a version for every conflicting field.")
            requests, pushed = outgoing(sheets, remote, merged, snapshot)
            if requests:
                client.write(requests)
                sheets, remote, _ = read_catalogs(client.snapshot(KINDS))
                if missing := pushed - remote.keys():
                    raise ValueError("Google accepted the update, but some record IDs could not be verified. "
                                     f"Check the freezer sheet for {', '.join(merged[key]['id'] for key in sorted(missing))}.")
            deleted = state.get("deletedRecords", ())
            remote = {key: record for key, record in remote.items() if key not in deleted}
            for key, record in remote.items():
                fields = merged.get(key, record)["fields"]
                for name, value in record["fields"].items():
                    if value and formula(sheets[record["kind"]].cell(record["row"] - 1, name)):
                        fields[name] = value
                merged[key] = make_entity(record["kind"], fields, origin=SOURCE,
                                          row=record["row"], sheet=record["sheet"])
            pull = self.changed_locally(state, merged)
            state["imported"].update(remote)
            for key in state["local"].keys() & remote.keys():
                source = state["local"][key]
                fresh = merged[key]
                state["local"][key] = {**fresh, "origin": source["origin"], "sourceOrigin": SOURCE}
            # Preserve local-only values even when a Google cell has a blank or failing formula.
            for key in merged.keys() - state["local"].keys():
                state["imported"][key] = merged[key]
            for kind, sheet in sheets.items():
                order[kind] = list(dict.fromkeys((*order[kind], *sheet.columns)))
            state["columnOrder"] = order
            state["sheetsSyncBaseline"] = {key: record["fields"] for key, record in merged.items()
                                          if key in remote}
            self.library.save(database, revision, state)
        self.pending = None
        return f"Synced {len(pull)} records to Main Hub and {len(pushed)} to Google Sheets."
