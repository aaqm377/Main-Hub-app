"""Library Records merge and Sheets write behavior without live Google access."""

from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from openpyxl import Workbook

from library_catalog import OLIGO_SEQUENCE, make_entity
from library_engine import LibrarySession
from library_sync import has_annealing_format, merge_records, outgoing, read_catalogs


def cell(value):
    key = "numberValue" if isinstance(value, (int, float)) else "stringValue"
    return {"userEnteredValue": {key: value}, "effectiveValue": {key: value}}


def tab(title, headers, *rows, sheet_id=0, height=100, width=26):
    return {"properties": {"title": title, "sheetId": sheet_id,
                           "gridProperties": {"rowCount": height, "columnCount": width}},
            "data": [{"rowData": [{"values": [cell(name) for name in headers]},
                                 *({"values": list(row)} for row in rows)]}]}


class FakeGoogle:
    def __init__(self, snapshot):
        self.data = deepcopy(snapshot)
        self.writes = []

    def snapshot(self, titles):
        return deepcopy(self.data)

    def write(self, requests):
        self.writes.extend(requests)
        for request in requests:
            if "updateCells" not in request:
                continue
            update = request["updateCells"]
            start = update["start"]
            grid = next(t for t in self.data["sheets"] if t["properties"]["sheetId"] == start["sheetId"])
            rows = grid["data"][0]["rowData"]
            while len(rows) <= start["rowIndex"]:
                rows.append({"values": []})
            cells = rows[start["rowIndex"]]["values"]
            while len(cells) <= start["columnIndex"]:
                cells.append({})
            value = update["rows"][0]["values"][0]
            cells[start["columnIndex"]] = {**value, "effectiveValue": value["userEnteredValue"]}


def project(code, **fields):
    return make_entity("project", {"Project Code": code, **fields})


class SheetSyncTests(unittest.TestCase):

    def test_annealing_format_accepts_omitted_zero_start_index(self):
        plain_prefix = {"format": {"bold": False}}
        bold_suffix = {"startIndex": 3, "format": {"bold": True}}
        cell = {"textFormatRuns": [plain_prefix, bold_suffix]}
        self.assertTrue(has_annealing_format(cell, "A😀tc", "tc"))
        self.assertFalse(has_annealing_format(cell, "A😀tc", "c"))
        self.assertTrue(has_annealing_format({"textFormatRuns": [{"format": {"bold": True}}]}, "tc", "tc"))

    def test_local_record_deletion_survives_sync_and_catalog_fallback(self):
        from functions.main_hub.plasmid_browser import PlasmidMap

        with TemporaryDirectory() as folder:
            workspace = Path(folder)
            indexed = PlasmidMap("pAQM099", "Indexed fixture", "Fully Cloned", "", workspace / "fixture.svg")
            library = LibrarySession(workspace, maps=lambda: (indexed,))
            google = FakeGoogle({"sheets": [
                tab("Project Catalog", ("Project Code", "Project Name"), [cell("projAQM001"), cell("Fixture")]),
            ]})
            library.sync.client = lambda _: google
            review = library.sync.review({})
            library.sync.apply(review["token"], {}, {})
            revision = library.handle({"action": "catalog"})["revision"]
            with self.assertRaisesRegex(ValueError, "no longer available"):
                library.handle({"action": "save_table", "kind": "project", "revision": revision,
                                "deletedRows": ["projaqm001", "paqm099"]})
            self.assertEqual(library.handle({"action": "catalog"})["revision"], revision)
            library.handle({"action": "save_table", "kind": "project", "revision": revision,
                            "deletedRows": ["projaqm001"]})
            revision = library.handle({"action": "catalog"})["revision"]
            library.handle({"action": "save_table", "kind": "plasmid", "revision": revision,
                            "deletedRows": ["paqm099"]})
            review = library.sync.review({})
            self.assertEqual((review["toMainHub"], review["toGoogle"]), (0, 0))
            library.sync.apply(review["token"], {}, {})
            self.assertEqual(library.handle({"action": "catalog"})["items"], [])
            self.assertEqual(google.writes, [])
            self.assertEqual(len(read_catalogs(google.data)[1]), 1)

    def test_unsaved_strain_stays_out_of_freezer_sheet(self):
        snapshot = {"sheets": [tab("-80C Strain Catalog", ["Strain Code", "Host Strain"], sheet_id=3)]}
        sheets, remote, _ = read_catalogs(snapshot)
        stored = make_entity("strain", {"Strain Code": "sAQM001", "Host Strain": "MG1655"})
        unsaved = make_entity("strain", {"Strain Code": "sAQM001U", "Host Strain": "MG1655"})
        external = make_entity("plasmid", {"Plasmid Code": "pAQM001E", "Plasmid Name": "External"})
        requests, pushed = outgoing(sheets, remote, {
            record["id"].casefold(): record for record in (stored, unsaved, external)
        }, snapshot)
        self.assertEqual(pushed, {"saqm001", "paqm001e"})
        self.assertTrue(any(request.get("addSheet", {}).get("properties", {}).get("title") == "Plasmids"
                            for request in requests))
    def test_recovers_workbook_order_after_legacy_sync_and_keeps_it_on_later_syncs(self):
        with TemporaryDirectory() as folder:
            workspace = Path(folder) / "experiments"
            workspace.mkdir()
            template = workspace.parent / "freezer_strain_list.xlsx"
            workbook = Workbook()
            workbook.active.title = "Project Catalog"
            original = ["Project Name", "Project Code", "Tracking", "Notes"]
            workbook.active.append(original)
            workbook.save(template)
            library = LibrarySession(workspace, maps=lambda: ())
            with library.storage(write=True) as (db, revision, state):
                fields = dict(sorted({"Project Code": "projAQM001", "Project Name": "Shared",
                                      "Tracking": "Active", "Notes": "Existing"}.items()))
                state["imported"] = {"projaqm001": make_entity("project", fields)}
                state["sheetsSyncBaseline"] = {"projaqm001": fields}
                library.save(db, revision, state)

            def columns():
                return library.handle({"action": "table", "kind": "project"})["table"]["columns"]

            self.assertEqual(columns(), original)
            google = FakeGoogle({"sheets": [tab("Project Catalog",
                                               ("Notes", "Extra", "Project Code", "Tracking", "Project Name"),
                                               [cell("Existing"), cell("New field"), cell("projAQM001"),
                                                cell("Active"), cell("Shared")])]})
            library.sync.client = lambda _: google
            for _ in range(2):
                review = library.sync.review({})
                library.sync.apply(review["token"], {}, {})
                self.assertEqual(columns(), original + ["Extra"])
                template.unlink(missing_ok=True)
            self.assertEqual(google.writes, [])
            table = library.handle({"action": "table", "kind": "project"})["table"]
            self.assertEqual(table["rows"][0]["cells"], ["Shared", "projAQM001", "Active", "Existing", "New field"])

    def test_two_directions_consistent_ids_and_stale_review(self):
        with TemporaryDirectory() as folder:
            library = LibrarySession(Path(folder))
            with library.storage(write=True) as (db, revision, state):
                state["local"] = {
                    "projaqm001": project("projAQM001", Notes="Added in Main Hub"),
                    "projaqm003": project("projAQM003", Notes="=literal text"),
                }
                library.save(db, revision, state)
            google = FakeGoogle({"sheets": [tab("Project Catalog", ("Project Code", "Project Name", "Notes"),
                                               [cell("projAQM1"), cell("Shared"), {}],
                                               [cell("projAQM002"), cell("Google only"), {}])]})
            library.sync.client = lambda _: google
            review = library.sync.review({})
            self.assertEqual((review["toMainHub"], review["toGoogle"]), (2, 2))
            self.assertEqual(google.writes, [])
            google.data["sheets"][0]["data"][0]["rowData"][1]["values"][1] = cell("Updated")
            with self.assertRaisesRegex(ValueError, "freezer sheet changed"):
                library.sync.apply(review["token"], {}, {})
            self.assertEqual(google.writes, [])
            review = library.sync.review({})
            library.sync.apply(review["token"], {}, {})
            with library.storage() as (_, _, state):
                self.assertEqual(state["local"]["projaqm001"]["fields"]["Project Name"], "Updated")
                self.assertIn("projaqm002", state["imported"])
            rows = google.data["sheets"][0]["data"][0]["rowData"]
            self.assertEqual(rows[1]["values"][0], cell("projAQM1"))
            self.assertEqual(rows[1]["values"][2], cell("Added in Main Hub"))
            self.assertEqual(rows[3]["values"][2], cell("=literal text"))
            again = library.sync.review({})
            self.assertEqual((again["toMainHub"], again["toGoogle"]), (0, 0))

    def test_conflicts_follow_saved_choices_and_local_revision_guard(self):
        with TemporaryDirectory() as folder:
            library = LibrarySession(Path(folder))
            with library.storage(write=True) as (db, revision, state):
                state["local"] = {"projaqm001": project("projAQM001", Notes="Main Hub changed")}
                state["sheetsSyncBaseline"] = {"projaqm001": {"Notes": "Previous"}}
                library.save(db, revision, state)
            google = FakeGoogle({"sheets": [tab("Project Catalog", ("Project Code", "Notes"),
                                               [cell("projAQM001"), cell("Google changed")])]})
            library.sync.client = lambda _: google
            review = library.sync.review({})
            self.assertEqual(len(review["conflicts"]), 1)
            with self.assertRaisesRegex(ValueError, "every conflicting field"):
                library.sync.apply(review["token"], {}, {})
            with library.storage(write=True) as (db, revision, state):
                library.save(db, revision, state)
            with self.assertRaisesRegex(ValueError, "Library Records changed"):
                library.sync.apply(review["token"], {}, {"0": "google"})
            review = library.sync.review({})
            library.sync.apply(review["token"], {}, {"0": "google"})
            self.assertEqual(google.writes, [])
            with library.storage() as (_, _, state):
                self.assertEqual(state["local"]["projaqm001"]["fields"]["Notes"], "Google changed")

    def test_write_payload_preserves_formula_and_writes_number_and_date_cells(self):
        computed = {"userEnteredValue": {"formulaValue": '=TEXT(C2,"000")'},
                    "effectiveValue": {"stringValue": "fAQM001"}}
        snapshot = {"sheets": [tab("PCR Catalog", ("Fragment Code", "Date", "Fragment Number",
                                                  "F-Primer", "R-Primer", "Primers (F, R)", "Tm"),
                                   [computed, {}, cell(1)],
                                   height=2,
                                   )]}
        pcr_tab = snapshot["sheets"][0]
        pcr_tab["tables"] = [{"tableId": "catalog", "range": {"sheetId": 0, "startRowIndex": 0,
                              "endRowIndex": 2, "startColumnIndex": 0, "endColumnIndex": 7}}]
        sheets, remote, _ = read_catalogs(snapshot)
        record = make_entity("pcr", {"Fragment Code": "fAQM002", "Date": "2025-01-01", "Tm": "65.1"})
        state = {"local": {"faqm002": record}, "imported": {}}
        merged, conflicts, _ = merge_records(state, sheets, remote)
        self.assertFalse(conflicts)
        requests, _ = outgoing(sheets, remote, merged, snapshot)
        self.assertEqual(requests[0]["appendDimension"]["length"], 1)
        self.assertEqual(requests[1]["updateTable"]["table"]["range"]["endRowIndex"], 3)
        operations = {request["updateCells"]["start"]["columnIndex"]: request["updateCells"]
                      for request in requests if "updateCells" in request}
        self.assertTrue(all(op["start"]["rowIndex"] == 2 for op in operations.values()))
        writes = {col: op["rows"][0]["values"][0] for col, op in operations.items()}
        self.assertIn('C3', writes[0]["userEnteredValue"]["formulaValue"])
        self.assertEqual(writes[1]["userEnteredValue"], {"numberValue": 45658})
        self.assertEqual(writes[1]["userEnteredFormat"]["numberFormat"]["type"], "DATE")
        self.assertEqual(writes[2]["userEnteredValue"], {"numberValue": 2})
        self.assertEqual(writes[6]["userEnteredValue"], {"numberValue": 65.1})

    def test_oligo_composition_adds_missing_headings_and_rich_text(self):
        snapshot = {"sheets": [tab("Oligo-Primers Catalog", ("Oligo Code", OLIGO_SEQUENCE),
                                   [cell("oAQM001"), cell("AGTC")])]}
        sheets, remote, _ = read_catalogs(snapshot)
        record = make_entity("oligo", {"Oligo Code": "oAQM001",
                                       "Overhang Sequence": "ag", "Annealing Sequence": "TC"})
        merged, conflicts, _ = merge_records({"imported": {}, "local": {"oaqm001": record}}, sheets, remote)
        self.assertEqual(conflicts, [])
        requests, _ = outgoing(sheets, remote, merged, snapshot)
        update = next(request["updateCells"] for request in requests if "updateCells" in request
                      and request["updateCells"]["start"]["columnIndex"] == 1)
        value = update["rows"][0]["values"][0]
        self.assertEqual(value["userEnteredValue"], {"stringValue": "AGtc"})
        self.assertEqual(value["textFormatRuns"], [{"startIndex": 2, "format": {"bold": True}}])
        headings = [r["updateCells"]["rows"][0]["values"][0]["userEnteredValue"]["stringValue"]
                    for r in requests if "updateCells" in r and r["updateCells"]["start"]["rowIndex"] == 0]
        self.assertEqual(headings, ["Overhang Sequence", "Annealing Sequence"])


if __name__ == "__main__":
    unittest.main()
