"""Library Hub workbook parsing, relationship review, and local persistence."""

import base64
import csv
from datetime import datetime
import io
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Font
from openpyxl.worksheet.datavalidation import DataValidation
from openpyxl.worksheet.table import Table

from library_catalog import CATALOGS, OLIGO_SEQUENCE, OLIGO_SEQUENCE_PARTS, read_workbook
from library_engine import LibrarySession


class LibraryTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.workspace = Path(temp.name)
        self.workbook = self.workspace / "fixture.xlsx"
        workbook = Workbook()
        workbook.remove(workbook.active)
        self.catalog_rows = {
            "oligo": [{"Oligo Code": "oAQM001", "Benchling Name": "Primer one", "Project Code": "projAQM00R",
                       OLIGO_SEQUENCE: "existing entry"},
                      {"Oligo Code": "EXT_002", "Benchling Name": "Legacy primer"},
                      {"Box": 2, "Position": 3}],
            "pcr": [{"Fragment Code": "fAQM027.1", "Fragment Number": 27.1, "F-Primer": "oAQM001",
                     "R-Primer": "EXT_002", "Template": "pAQM090"},
                    {"Fragment Code": "fAQM027", "Fragment Number": 27, "F-Primer": "oAQM099"}],
            "assembly": [{"Assembly Code": "aAQM013.1", "Plasmid Code": "pAQM013", "Plasmid Name": "Fixture product",
                          "Fragment Numbers (PCR)": "27.1", "Type": "Golden Gate", "Project Code": "projAQM00R"}],
            "strain": [{"Strain Code": "sAQM001", "Plasmid(s)": "pAQM013, pAQM090", "Host Strain": "Host"}],
            "colony": [{"Colony PCR Code": "cAQM001", "Assembly": "aAQM013.1", "F-Primer": "EXT_002"}],
            "project": [{"Project Code": "projAQM00R", "Project Name": "Fixture project"},
                        {"Project Code": "projAQM00X"}, {"Project Code": "projAQM00X"}],
        }
        for kind, rows in self.catalog_rows.items():
            spec = CATALOGS[kind]
            sheet = workbook.create_sheet(spec.sheet)
            # Match the existing workbook, which predates the extra Library Hub fields.
            columns = [field for field in spec.fields if field not in OLIGO_SEQUENCE_PARTS]
            sheet.append(columns)
            for row in rows:
                sheet.append([row.get(key) for key in columns])
        stocks = workbook.create_sheet("-20C Plasmid Catalog")
        stocks.append(["Box", "Position", "Plasmid", "Date", "Notes"])
        stocks.append([1, 7, "pAQM080", None, None])
        workbook.save(self.workbook)

        def maps():
            return (
                SimpleNamespace(identifier="pAQM013", name="Fixture product", category="Fully Cloned",
                                path=self.workspace / "product.svg", resources=()),
                SimpleNamespace(identifier="pAQM090", name="Fixture template", category="Fully Cloned",
                                path=self.workspace / "template.svg", resources=()),
            )
        self.session = LibrarySession(self.workspace, maps=maps)

    def call(self, action, **payload):
        return self.session.handle({"action": action, **payload})

    def import_rows(self):
        review = self.call("review_import", path=str(self.workbook))["importReview"]
        return self.call("import", token=review["token"])

    def test_strain_search_includes_plasmid_references_with_parentheses(self):
        self.import_rows()
        detail = self.call("detail", id="saqm001")["detail"]
        self.call("save", id="saqm001", kind="strain", revision=detail["revision"],
                  fields={"Strain Code": "sAQM001", "Host Strain": "Host",
                          "Plasmid(s)": "Fixture product (pAQM013)\nFixture template (pAQM090)"})
        strain, = [item for item in self.call("catalog")["items"] if item["kind"] == "strain"]
        self.assertIn("Host", strain["search"])
        self.assertIn("(pAQM013)", strain["search"])
        self.assertIn("(pAQM090)", strain["search"])

    def test_plasmid_labels_use_catalog_names_without_rewriting_edit_values(self):
        self.import_rows()
        self.call("create_table", kind="plasmid", revision=self.call("catalog")["revision"],
                  fields={"Plasmid Code": "pAQM013E", "Plasmid Name": "External construct (pAQM013E)"})
        raw = "Fixture template (pAQM090)\npAQM013E"
        self.call("save_table", kind="strain", revision=self.call("catalog")["revision"],
                  changes={"saqm001": {"Plasmid(s)": raw}})
        displayed = "(pAQM090) Fixture template\n(pAQM013E) External construct"

        items = {item["id"]: item for item in self.call("catalog")["items"]}
        self.assertEqual(items["paqm013"]["displayTitle"], "(pAQM013) Fixture product")
        self.assertEqual(items["paqm013e"]["displayTitle"], "(pAQM013E) External construct")
        self.assertIn(displayed, items["saqm001"]["search"])
        self.assertIn(raw, items["saqm001"]["search"])
        plasmid = self.call("detail", id="paqm013e")["detail"]
        self.assertEqual(plasmid["displayTitle"], "(pAQM013E) External construct")
        self.assertEqual(plasmid["title"], "External construct (pAQM013E)")
        strain = self.call("detail", id="saqm001")["detail"]
        field = next(field for field in strain["fields"] if field["id"] == "Plasmid(s)")
        self.assertEqual(field["displayValue"], displayed)
        self.assertEqual(field["value"], raw)

        tables = {entry["id"]: entry["table"] for entry in self.call("table")["tables"]}
        strain_row, = tables["strain"]["rows"]
        self.assertEqual(strain_row["displayValues"]["Plasmid(s)"], displayed)
        self.assertEqual(strain_row["cells"][tables["strain"]["columns"].index("Plasmid(s)")], raw)
        plasmid_row = next(row for row in tables["plasmid"]["rows"] if row["id"] == "paqm013e")
        self.assertEqual(plasmid_row["displayValues"]["Plasmid Name"], plasmid["displayTitle"])
        with self.session.storage() as (_, _, state):
            self.assertEqual(state["local"]["saqm001"]["fields"]["Plasmid(s)"], raw)

    def test_catalog_search_includes_every_table_cell(self):
        self.import_rows()
        self.call("save", id="oaqm001", kind="oligo", revision=self.call("catalog")["revision"],
                  fields={"Oligo Code": "oAQM001", "Overhang Sequence": "AG", "Annealing Sequence": "tc",
                          "Tracking": "custom value", "Notes": "first line\nsecond line"})
        items = {item["id"]: item for item in self.call("catalog")["items"]}
        groups = self.call("table")["tables"]
        self.assertEqual({group["id"] for group in groups}, set(CATALOGS))
        for group in groups:
            for row in group["table"]["rows"]:
                with self.subTest(kind=group["id"], record=row["id"]):
                    for value in filter(None, row["cells"]):
                        self.assertIn(value, items[row["id"]]["search"])
        self.assertIn("AGtc", items["oaqm001"]["search"])
        self.assertIn("custom value", items["oaqm001"]["search"])
        self.assertIn("aAQM013.1", items["paqm013"]["search"])

    def test_preserves_revision_ids_and_typed_relationships(self):
        rows, notices = read_workbook(self.workbook)
        self.assertEqual(notices, [])
        self.assertEqual(len(rows), 8)
        original = self.workbook.read_bytes()
        self.import_rows()
        strain = self.call("detail", id="saqm001")["detail"]
        upstream = {edge["source"] for tier in strain["upstream"] for edge in tier["links"]}
        self.assertTrue({"paqm013", "aaqm013.1", "faqm027.1", "oaqm001", "ext_002"} <= upstream)
        self.assertNotIn("faqm027", upstream)
        self.assertTrue(self.call("detail", id="faqm027")["detail"]["issues"])
        plasmid = self.call("detail", id="paqm013")["detail"]
        self.assertTrue(plasmid["diagram"]["path"].endswith("product.svg"))
        self.assertFalse(any(edge["label"] == "Freezer stock" for edge in plasmid["related"]))
        self.assertEqual(self.workbook.read_bytes(), original)

    def test_genbank_viewer_preserves_joined_locations_and_primer_provenance(self):
        self.import_rows()
        source = self.workspace / "fixture.gb"
        source.write_text(
            "LOCUS       TEST                      24 bp    DNA     circular SYN 21-NOV-2026\n"
            "DEFINITION  Synthetic viewer fixture.\n"
            "ACCESSION   VIEW01\n"
            "VERSION     VIEW01.1\n"
            "FEATURES             Location/Qualifiers\n"
            "     primer_bind     complement(join(21..24,1..4))\n"
            '                     /label="oAQM001"\n'
            "     misc_feature    5..10\n"
            '                     /note="A test annotation"\n'
            "     primer          9..16\n"
            '                     /label="oAQM001"\n'
            "ORIGIN\n"
            "        1 acgtacgtac gtacgtacgt acgt\n"
            "//\n",
            encoding="utf-8",
        )
        original = source.read_bytes()
        document = self.call("genbank_document", id="pAQM090", path=str(source))["genbankDocument"]
        molecule, = document["records"]
        self.assertEqual((molecule["topology"], molecule["length"], molecule["sequence"]),
                         ("circular", 24, "ACGT" * 6))
        primer, feature, annotated_primer = molecule["features"]
        self.assertEqual(primer["type"], "primer_bind")
        self.assertTrue(primer["isPrimer"])
        self.assertEqual(primer["oligo"]["id"], "oaqm001")
        self.assertEqual(primer["segments"], [
            {"start": 0, "end": 4, "strand": -1}, {"start": 20, "end": 24, "strand": -1},
        ])
        self.assertEqual(feature["qualifiers"]["note"], ["A test annotation"])
        self.assertFalse(feature["isPrimer"])
        self.assertTrue(annotated_primer["isPrimer"])
        self.assertEqual(annotated_primer["oligo"]["id"], "oaqm001")
        related = {item["code"]: item for item in document["relatedPrimers"]}
        self.assertEqual(related["EXT_002"]["uses"], [
            {"id": "faqm027.1", "code": "fAQM027.1", "role": "Reverse primer"},
        ])
        self.assertEqual(related["oAQM001"]["uses"][0]["role"], "Forward primer")
        self.assertNotIn("segments", related["EXT_002"])

        standalone = self.call("genbank_document", path=str(source))["genbankDocument"]
        self.assertEqual(standalone["relatedPrimers"], [])
        self.assertEqual(standalone["records"][0]["features"][0]["oligo"]["id"], "oaqm001")
        self.assertEqual(source.read_bytes(), original)
        invalid = source.with_name("empty.gbk")
        invalid.write_text("", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "no readable GenBank records"):
            self.call("genbank_document", path=str(invalid))

        draft = {"name": "Origin-spanning translation", "start": 21, "count": 8, "strand": -1, "frame": 1}
        request = {"path": str(source), "sequenceKey": molecule["sequenceKey"], "translation": draft}
        saved = self.call("genbank_save_translation", **request)["genbankFeature"]
        self.assertEqual(saved["segments"], [
            {"start": 0, "end": 4, "strand": -1}, {"start": 22, "end": 24, "strand": -1},
        ])
        self.assertEqual(saved["qualifiers"]["translation"], ["TY"])
        self.assertEqual(saved["qualifiers"]["translation_strand"], ["-1"])
        self.assertEqual(self.call("genbank_save_translation", **request)["genbankFeature"], saved)
        undirected = self.call("genbank_save_translation", **{
            **request, "translation": {**draft, "name": "Undirected translation", "direction": 0},
        })["genbankFeature"]
        self.assertEqual(undirected["qualifiers"]["translation"], saved["qualifiers"]["translation"])
        self.assertEqual(undirected["segments"], [
            {"start": 22, "end": 24, "strand": 0}, {"start": 0, "end": 4, "strand": 0},
        ])

        annotations = []
        for direction in (1, -1, 0):
            annotation = {"name": f"Selection {direction}", "start": 21, "count": 8, "direction": direction}
            plain = self.call("genbank_save_annotation", path=str(source), sequenceKey=molecule["sequenceKey"],
                              annotation=annotation)["genbankFeature"]
            spans = [(21, 24), (0, 5)]
            if direction < 0:
                spans.reverse()
            self.assertEqual(plain["segments"], [
                {"start": start, "end": end, "strand": direction} for start, end in spans
            ])
            annotations.append(plain)
        with self.assertRaisesRegex(ValueError, "annotation direction"):
            self.call("genbank_save_annotation", path=str(source), sequenceKey=molecule["sequenceKey"],
                      annotation={**annotation, "direction": 2})

        reopened, = LibrarySession(self.workspace, maps=lambda: ()).handle(
            {"action": "genbank_document", "path": str(source)}
        )["genbankDocument"]["records"]
        self.assertEqual(reopened["features"], standalone["records"][0]["features"] + [saved, undirected] + annotations)
        self.assertEqual(source.read_bytes(), original)
        source.write_bytes(original.replace(b"acgtacgtac", b"gcgtacgtac", 1))
        with self.assertRaisesRegex(ValueError, "has changed"):
            self.call("genbank_save_translation", **request)

    def test_genbank_edits_saved_and_imported_annotations_without_rewriting_source(self):
        source = self.workspace / "annotation-edits.gb"
        source.write_text(
            "LOCUS       TEST                       9 bp    DNA     linear   SYN 21-NOV-2026\n"
            "DEFINITION  Synthetic viewer fixture.\n"
            "ACCESSION   VIEW02\n"
            "FEATURES             Location/Qualifiers\n"
            "     CDS             1..9\n"
            '                     /label="Imported coding feature"\n'
            '                     /translation="MA"\n'
            "ORIGIN\n"
            "        1 atggcttaa\n"
            "//\n",
            encoding="utf-8",
        )
        original = source.read_bytes()
        record, = self.call("genbank_document", path=str(source))["genbankDocument"]["records"]
        imported, = record["features"]
        request = {"path": str(source), "sequenceKey": record["sequenceKey"]}
        renamed = self.call("genbank_rename_annotation", **request, annotationID=imported["id"],
                            annotationKey=imported["annotationKey"], annotationName="  Curated label  ")["genbankFeature"]
        self.assertEqual(renamed["label"], "Curated label")
        self.assertEqual(renamed["qualifiers"], imported["qualifiers"])
        reopened, = self.call("genbank_document", path=str(source))["genbankDocument"]["records"]
        self.assertEqual(reopened["features"], [renamed])
        self.call("genbank_delete_annotation", **request, annotationID=renamed["id"],
                  annotationKey=renamed["annotationKey"])
        with self.assertRaisesRegex(ValueError, "already been deleted"):
            self.call("genbank_rename_annotation", **request, annotationID=renamed["id"],
                      annotationKey=renamed["annotationKey"], annotationName="Stale edit")
        self.assertEqual(source.read_bytes(), original)

        saved = self.call("genbank_save_translation", **request, translation={
            "name": "Saved translation", "start": 0, "count": 9, "strand": -1, "frame": 0, "direction": 1,
        })["genbankFeature"]
        self.assertEqual(saved["qualifiers"]["translation_strand"], ["-1"])
        self.assertEqual(saved["segments"][0]["strand"], 1)
        with self.assertRaisesRegex(ValueError, "annotation name"):
            self.call("genbank_rename_annotation", **request, annotationID=saved["id"],
                      annotationKey=saved["annotationKey"], annotationName=" ")
        renamed_saved = self.call("genbank_rename_annotation", **request, annotationID=saved["id"],
                                  annotationKey=saved["annotationKey"], annotationName="Updated")["genbankFeature"]
        self.assertEqual(renamed_saved["id"], saved["id"])
        self.assertEqual(renamed_saved["segments"], saved["segments"])
        self.assertEqual(renamed_saved["qualifiers"], saved["qualifiers"])
        with self.assertRaisesRegex(ValueError, "annotation has changed"):
            self.call("genbank_delete_annotation", **request, annotationID=saved["id"], annotationKey=saved["annotationKey"])
        reopened, = self.call("genbank_document", path=str(source))["genbankDocument"]["records"]
        self.assertEqual(reopened["features"], [renamed_saved])
        self.call("genbank_delete_annotation", **request, annotationID=renamed_saved["id"],
                  annotationKey=renamed_saved["annotationKey"])
        reopened, = self.call("genbank_document", path=str(source))["genbankDocument"]["records"]
        self.assertEqual(reopened["features"], [])
        self.assertEqual(source.read_bytes(), original)

    def test_new_plasmid_can_link_a_genbank_source_without_an_indexed_diagram(self):
        added = self.call("create_table", kind="plasmid", revision=self.call("catalog")["revision"],
                          fields={"Plasmid Code": "pAQM101E", "Plasmid Name": "Sequence fixture"})
        key = added["selectedID"]
        detail = self.call("detail", id=key)["detail"]
        self.assertIsNone(detail["diagram"])
        self.assertIsNone(detail["genbankPath"])
        self.assertNotIn("GenBank", self.call("table", kind="plasmid")["table"]["columns"])
        source = self.workspace / "source.gbk"
        source.write_text(
            "LOCUS       TEST                       9 bp    DNA     circular SYN 09-DEC-2026\n"
            "DEFINITION  Synthetic GenBank file fixture.\n"
            "ACCESSION   VIEW03\n"
            "FEATURES             Location/Qualifiers\n"
            "ORIGIN\n"
            "        1 atggcttaa\n"
            "//\n",
            encoding="utf-8",
        )
        before = source.read_bytes()
        request = {"id": key, "path": str(source), "revision": detail["revision"]}
        self.call("genbank_attach_source", **request)
        reopened = LibrarySession(self.workspace, maps=lambda: ())
        saved = reopened.handle({"action": "detail", "id": key})["detail"]
        self.assertEqual(saved["genbankPath"], str(source.resolve()))
        self.assertEqual(saved["fields"], detail["fields"])
        self.assertIsNone(saved["diagram"])
        document = reopened.handle({"action": "genbank_document", "id": key, "path": saved["genbankPath"]})
        self.assertEqual(document["genbankDocument"]["records"][0]["length"], 9)
        self.assertEqual(source.read_bytes(), before)

        alternate = self.workspace / "alternate.genbank"
        alternate.write_bytes(before)
        with self.assertRaisesRegex(ValueError, "library changed"):
            self.call("genbank_attach_source", **{**request, "path": str(alternate)})
        self.call("genbank_attach_source", **{**request, "path": str(alternate), "revision": saved["revision"]})
        self.assertEqual(self.call("detail", id=key)["detail"]["genbankPath"], str(alternate.resolve()))
        invalid = self.workspace / "empty.gbk"
        invalid.touch()
        with self.assertRaisesRegex(ValueError, "no readable GenBank records"):
            self.call("genbank_attach_source", **{
                **request, "path": str(invalid), "revision": self.call("catalog")["revision"],
            })
        self.assertEqual(self.call("detail", id=key)["detail"]["genbankPath"], str(alternate.resolve()))

    def test_genbank_restriction_sites_respect_strand_and_topology(self):
        from Bio import SeqIO
        from Bio.Seq import Seq
        from Bio.SeqRecord import SeqRecord

        bases = "ATTC" + "C" * 6 + "GGTCTC" + "C" * 14 + "GAGACC" + "C" * 9 + "GA"
        molecule = SeqRecord(Seq(bases), id="SITE-CHECK", annotations={"molecule_type": "DNA"})
        source = self.workspace / "sites.gb"

        def scan(topology):
            molecule.annotations["topology"] = topology
            SeqIO.write(molecule, source, "genbank")
            record, = self.call("genbank_document", path=str(source))["genbankDocument"]["records"]
            matches = self.call("genbank_restrictions", path=str(source), sequenceKey=record["sequenceKey"])
            return {enzyme["name"]: enzyme for enzyme in matches["genbankRestrictions"]}

        circular = scan("circular")
        self.assertEqual(circular["EcoRI"]["sites"], [
            {"start": len(bases) - 2, "count": 6, "strand": 1,
             "cuts": [{"forward": len(bases) - 1, "reverse": 3, "stagger": 4}]},
        ])
        self.assertEqual(circular["BsaI"]["sites"], [
            {"start": 10, "count": 6, "strand": 1, "cuts": [{"forward": 17, "reverse": 21, "stagger": 4}]},
            {"start": 30, "count": 6, "strand": -1, "cuts": [{"forward": 25, "reverse": 29, "stagger": 4}]},
        ])
        linear = scan("linear")
        self.assertNotIn("EcoRI", linear)
        self.assertEqual(linear["BsaI"], circular["BsaI"])

    def test_stock_migration_and_exports(self):
        self.import_rows()
        with self.session.storage(write=True) as (database, revision, state):
            for section, position in (("imported", 7), ("local", 8)):
                state[section][f"stock 1-{position}"] = {
                    "id": f"Stock 1-{position}", "kind": "stock", "title": "pAQM080"
                }
            self.session.save(database, revision, state)

        catalog = self.call("catalog")
        self.assertEqual(catalog["revision"], revision + 2)
        self.assertNotIn("stock", {schema["id"] for schema in catalog["schemas"]})
        ids = {item["id"] for item in catalog["items"]}
        self.assertFalse({"stock 1-7", "stock 1-8", "paqm080"} & ids)
        self.assertTrue({"paqm013", "paqm090"} <= ids)
        with self.session.storage() as (database, _, _):
            stored_revision, state = self.session.read_state(database)
            self.assertEqual(stored_revision, catalog["revision"])
            self.assertNotIn("stock 1-7", state["imported"])
            self.assertNotIn("stock 1-8", state["local"])
        export = self.call("export", id="paqm090", includeSheet=True)["export"]
        self.assertEqual(export["sheet"], "Plasmids")
        self.assertEqual(list(csv.DictReader(io.StringIO(export["csv"])))[0]["Source assembly"], "aAQM013.1")

    def test_category_table_keeps_worksheet_columns_and_row_order(self):
        workbook = Workbook()
        sheet = workbook.active
        sheet.title = "Project Catalog"
        sheet.append(["Project Name", "Project Code", "Tracking", "Notes", "Column 1"])
        sheet.append(["Second by ID", "projAQM011", "active", None, None])
        sheet.append(["First by ID", "projAQM010", None, "source notes", None])
        workbook.save(self.workbook)
        self.import_rows()
        revision = self.call("catalog")["revision"]
        self.call("save", id="projaqm011", revision=revision, kind="project",
                  fields={"Project Code": "projAQM011", "Project Name": "Local name",
                          "Tracking": "active", "Notes": ""})
        table = self.call("table", kind="project")["table"]
        self.assertEqual(table["columns"], ["Project Name", "Project Code", "Tracking", "Notes"])
        self.assertEqual(table["rows"], [
            {"id": "projaqm011", "editable": True, "cells": ["Local name", "projAQM011", "active", ""]},
            {"id": "projaqm010", "editable": True, "cells": ["First by ID", "projAQM010", "", "source notes"]},
        ])
        grouped = self.call("table", kind="")["tables"]
        self.assertEqual({group["id"]: group["table"] for group in grouped}["project"], table)

    def test_all_tables_keep_category_schemas_and_multiline_metadata(self):
        self.import_rows()
        strain = self.call("detail", id="saqm001")["detail"]
        fields = {field["id"]: field["value"] for field in strain["fields"]}
        fields.update({"Notes": "First line\nSecond line\nThird line", "Reviewed By": ""})
        self.call("save", id=strain["id"], revision=strain["revision"], kind="strain", fields=fields)
        groups = {group["id"]: group["table"] for group in self.call("table", kind="")["tables"]}
        self.assertEqual(set(groups), set(CATALOGS))
        for kind, group in groups.items():
            self.assertTrue(set(CATALOGS[kind].fields) <= set(group["columns"]))
            self.assertEqual(group, self.call("table", kind=kind)["table"])
        columns = groups["strain"]["columns"]
        row = dict(zip(columns, groups["strain"]["rows"][0]["cells"]))
        self.assertEqual(row["Notes"], fields["Notes"])
        self.assertEqual(row["Reviewed By"], "")
        self.assertNotIn("Reviewed By", groups["assembly"]["columns"])

    def test_table_saves_changed_cells_atomically_and_preserves_workbook_columns(self):
        self.import_rows()
        workbook_bytes = self.workbook.read_bytes()
        reply = self.call("table", kind="oligo")
        table = reply["table"]
        revision = reply["revision"]
        overhang, binding = OLIGO_SEQUENCE_PARTS
        sequence_index = table["columns"].index(OLIGO_SEQUENCE)
        self.assertEqual(table["columns"][sequence_index - 2:sequence_index], [overhang, binding])
        self.assertEqual(table["rows"][0]["cells"][sequence_index - 2:sequence_index + 1],
                         ["", "", "existing entry"])
        self.assertNotIn("Oligo Code", table["editableColumns"])

        with self.assertRaisesRegex(ValueError, "cannot be edited"):
            self.call("save_table", kind="oligo", revision=revision,
                      changes={"oaqm001": {"Notes": "Would be partial"}, "ext_002": {"Oligo Code": "oAQM200"}})
        self.assertEqual(self.call("table", kind="oligo")["table"], table)
        self.assertEqual(self.call("catalog")["revision"], revision)

        edits = {"oaqm001": {binding: "draft metadata", "Notes": "Updated note"},
                 "ext_002": {"Benchling Name": "Updated primer"}}
        self.call("save_table", kind="oligo", revision=revision, changes=edits)
        first = self.call("detail", id="oaqm001")["detail"]
        self.assertEqual(first["revision"], revision + 1)
        self.assertEqual(first["row"], 2)
        fields = {field["id"]: field["value"] for field in first["fields"]}
        self.assertEqual((fields[binding], fields[overhang], fields[OLIGO_SEQUENCE]),
                         ("draft metadata", "", "existing entry"))
        self.assertEqual(self.call("detail", id="ext_002")["detail"]["title"], "Updated primer")
        with self.assertRaisesRegex(ValueError, "library changed"):
            self.call("save_table", kind="oligo", revision=revision, changes=edits)
        self.import_rows()
        exported = self.call("export", id="oaqm001")["export"]
        pasted = next(csv.reader(io.StringIO(exported["tsv"]), delimiter="\t"))
        self.assertEqual(pasted[3], "existing entry")
        self.assertEqual(next(csv.DictReader(io.StringIO(exported["csv"])))[binding], "draft metadata")
        self.assertEqual(self.workbook.read_bytes(), workbook_bytes)

    def test_table_editors_enforce_types_and_preserve_workbook_choices(self):
        self.import_rows()
        reply = self.call("table", kind="oligo")
        editors = reply["table"]["editors"]
        revision = reply["revision"]
        self.assertEqual(editors["Type"]["choices"], ("Primer", "Oligo Anneal"))
        self.assertIn("Forward, backbone", editors["Description"]["choices"])
        self.assertNotIn("Forward", editors["Description"]["choices"])
        self.assertTrue(editors["Description"]["allowOther"])
        self.assertEqual(editors["Date Ordered"]["kind"], "date")
        self.assertEqual(editors["Position"]["kind"], "integer")
        self.assertNotIn("Scale", editors)

        key = "oaqm001"
        for field, value, message in (
            ("Type", "Unlisted", "dropdown"),
            ("Position", "3.5", "whole number"),
            ("Date Ordered", "2026-02-30", "calendar date"),
        ):
            with self.assertRaisesRegex(ValueError, message):
                self.call("save_table", kind="oligo", revision=revision,
                          changes={key: {"Notes": "Pending update", field: value}})
        self.assertEqual(self.call("catalog")["revision"], revision)
        self.call("save_table", kind="oligo", revision=revision, changes={key: {
            "Type": "Primer", "Description": "Additional label", "Position": "5", "Date Ordered": "2026-11-21"
        }})
        saved = {field["id"]: field["value"] for field in self.call("detail", id=key)["detail"]["fields"]}
        self.assertEqual((saved["Type"], saved["Description"], saved["Position"], saved["Date Ordered"]),
                         ("Primer", "Additional label", "5", "2026-11-21"))

        reply = self.call("table", kind="pcr")
        self.assertEqual(reply["table"]["editors"]["Fragment Number"]["kind"], "number")
        self.assertEqual(reply["table"]["editors"]["Primers (F, R)"]["kind"], "formula")
        self.assertNotIn("Primers (F, R)", reply["table"]["editableColumns"])
        self.call("save_table", kind="pcr", revision=reply["revision"],
                  changes={"faqm027.1": {"Date": "--", "Tm": "59.5"}})
        assembly = self.call("table", kind="assembly")["table"]
        self.assertIn("SCRAPPED", assembly["editors"]["Date"]["markers"])

    def test_oligo_sequence_composes_manual_parts_and_preserves_legacy_value(self):
        self.import_rows()
        overhang, annealing = OLIGO_SEQUENCE_PARTS
        with self.session.storage(write=True) as (database, revision, state):
            state["imported"]["oaqm001"]["fields"]["Binding Sequence"] = "Binding"
            self.session.save(database, revision, state)

        key = "oaqm001"
        detail = self.call("detail", id=key)["detail"]
        initial = {field["id"]: field for field in detail["fields"]}
        self.assertNotIn("Binding Sequence", initial)
        self.assertEqual(initial[annealing]["value"], "binding")
        self.assertEqual(initial[annealing]["boldSuffix"], "binding")
        self.assertEqual(initial[OLIGO_SEQUENCE]["value"], "existing entry")
        self.assertIsNone(initial[OLIGO_SEQUENCE]["boldSuffix"])
        self.call("save_table", kind="oligo", revision=detail["revision"],
                  changes={key: {overhang: "PreFiX"}})

        reply = self.call("table", kind="oligo")
        table = reply["table"]
        row = next(row for row in table["rows"] if row["id"] == key)
        self.assertEqual(row["cells"][table["columns"].index(OLIGO_SEQUENCE)], "PREFIXbinding")
        self.assertEqual(row["boldSequenceSuffix"], "binding")
        self.assertNotIn(OLIGO_SEQUENCE, table["editableColumns"])
        self.assertNotIn(OLIGO_SEQUENCE, table["newRecordColumns"])
        detail = self.call("detail", id=key)["detail"]
        fields = {field["id"]: field for field in detail["fields"]}
        self.assertEqual(fields[overhang]["value"], "PREFIX")
        self.assertNotIn("boldSuffix", fields[overhang])
        self.assertEqual(fields[OLIGO_SEQUENCE]["value"], "PREFIXbinding")
        self.assertEqual(fields[OLIGO_SEQUENCE]["boldSuffix"], "binding")
        exported = self.call("export", id=key, includeSheet=True)["export"]
        first = next(csv.DictReader(io.StringIO(exported["csv"])))
        self.assertEqual(first[OLIGO_SEQUENCE], "PREFIXbinding")
        self.assertEqual(next(csv.reader(io.StringIO(exported["tsv"]), delimiter="\t"))[3], "PREFIXbinding")

        self.call("save", id=key, kind="oligo", revision=reply["revision"],
                  fields={"Oligo Code": "oAQM001", overhang: "PREFIX", annealing: ""})
        fallback = {field["id"]: field for field in self.call("detail", id=key)["detail"]["fields"]}
        self.assertEqual(fallback[OLIGO_SEQUENCE]["value"], "existing entry")
        created = self.call("create_table", kind="oligo", revision=self.call("catalog")["revision"],
                            fields={"Oligo Code": "ENTRY-NO-OVERHANG", annealing: "SuFfiX"})
        new_fields = {field["id"]: field for field in self.call("detail", id=created["selectedID"])["detail"]["fields"]}
        self.assertEqual(new_fields[OLIGO_SEQUENCE]["value"], "suffix")
        self.assertEqual(new_fields[OLIGO_SEQUENCE]["boldSuffix"], "suffix")

    def test_create_table_record_validates_and_persists_without_overwriting(self):
        self.import_rows()
        reply = self.call("table", kind="oligo")
        revision = reply["revision"]
        self.assertIn("Oligo Code", reply["table"]["newRecordColumns"])
        self.assertNotIn("Oligo Code", reply["table"]["editableColumns"])
        with self.assertRaisesRegex(ValueError, "whole number"):
            self.call("create_table", kind="oligo", revision=revision,
                      fields={"Oligo Code": "ENTRY-NEW", "Position": "2.5"})
        self.assertEqual(self.call("catalog")["revision"], revision)

        created = self.call("create_table", kind="oligo", revision=revision,
                            fields={"Oligo Code": "ENTRY-NEW", "Position": "8", "Notes": "Test entry"})
        self.assertEqual(created["selectedID"], "entry-new")
        table = self.call("table", kind="oligo")
        new_row = next(row for row in table["table"]["rows"] if row["id"] == "entry-new")
        self.assertEqual(new_row["cells"][table["table"]["columns"].index("Notes")], "Test entry")
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.call("create_table", kind="oligo", revision=table["revision"],
                      fields={"Oligo Code": "entry-new", "Notes": "Replacement"})
        self.assertEqual(self.call("table", kind="oligo"), table)

        pcr = self.call("table", kind="pcr")["table"]
        self.assertIn("Fragment Code", pcr["newRecordColumns"])
        self.assertNotIn("Primers (F, R)", pcr["newRecordColumns"])

    def test_external_plasmid_and_unsaved_strain_form_typed_links(self):
        self.import_rows()
        revision = self.call("catalog")["revision"]
        plasmid = self.call("create_table", kind="plasmid", revision=revision,
                            fields={"Plasmid Code": "pAQM013e", "Plasmid Name": "External construct"})
        self.assertEqual(plasmid["selectedID"], "paqm013e")
        revision = self.call("catalog")["revision"]
        strain_fields = {"Strain Code": "sAQM001u", "Host Strain": "MG1655",
                         "Plasmid(s)": "(pAQM013) Fixture product, (pAQM013E) External construct"}
        with self.assertRaisesRegex(ValueError, "^Leave Box and Position"):
            self.call("create_table", kind="strain", revision=revision,
                      fields={**strain_fields, "Position": "7"})
        with self.assertRaisesRegex(ValueError, "valid Strain Code"):
            self.call("create_table", kind="strain", revision=revision,
                      fields={**strain_fields, "Strain Code": "sAQM001E"})
        strain = self.call("create_table", kind="strain", revision=revision, fields=strain_fields)
        self.assertEqual(strain["selectedID"], "saqm001u")
        with self.session.storage() as (_, _, state):
            records, links, issues, *_ = self.session.graph(state)
        self.assertEqual(records["saqm001u"]["id"], "sAQM001U")
        self.assertEqual(records["paqm013e"]["id"], "pAQM013E")
        self.assertEqual({link["source"] for link in links
                          if link["target"] == "saqm001u" and link["label"] == "Plasmid in strain"},
                         {"paqm013", "paqm013e"})
        self.assertFalse(issues["saqm001u"])

    def test_host_only_strain_accepts_explicit_none(self):
        self.import_rows()
        self.call("create_table", kind="strain", revision=self.call("catalog")["revision"],
                  fields={"Strain Code": "sAQM002", "Host Strain": "MG1655", "Plasmid(s)": "None"})
        detail = self.call("detail", id="saqm002")["detail"]
        self.assertEqual(detail["issues"], [])
        self.assertEqual(detail["upstream"], [])
        fields = {field["id"]: field["value"] for field in detail["fields"]}
        self.assertEqual(fields["Plasmid(s)"], "None")

    def test_tm_fragment_reads_only_linked_annealing_sequences_and_recorded_polymerase(self):
        self.import_rows()
        overhang, annealing = OLIGO_SEQUENCE_PARTS
        self.call("save_table", kind="oligo", revision=self.call("catalog")["revision"],
                  changes={"oaqm001": {overhang: "ACAC", annealing: "acgttgcactacgcatacga"},
                           "ext_002": {annealing: "gtcgatacctgcatgaatcggtac"}})
        self.call("save_table", kind="pcr", revision=self.call("catalog")["revision"],
                  changes={"faqm027.1": {"Polymerase": "Phusion", "Tm": "65.4"}})
        revision = self.call("catalog")["revision"]
        fragment = self.call("tm_fragment", id="faqm027.1")["tmFragment"]
        self.assertEqual(fragment["profile"], "phusion")
        self.assertEqual(fragment["polymerase"], "Phusion")
        self.assertEqual(fragment["recordedTemperature"], 65.4)
        self.assertEqual(fragment["forward"], "acgttgcactacgcatacga")
        self.assertEqual(fragment["reverse"], "gtcgatacctgcatgaatcggtac")
        result = self.call("calculate_tm", tm={**fragment, "concentration": "0.5"})["tmResult"]
        self.assertAlmostEqual(result["annealingTemperature"], 64.7, places=1)
        self.assertEqual(self.call("catalog")["revision"], revision)
        with self.assertRaisesRegex(ValueError, "needs one linked forward primer"):
            self.call("tm_fragment", id="faqm027")

    def test_tm_catalog_provides_oligo_ids_and_saved_annealing_portions(self):
        self.import_rows()
        overhang, annealing = OLIGO_SEQUENCE_PARTS
        initial = self.call("tm_catalog")["tmCatalog"]
        self.assertEqual(initial["fragments"], [
            {"id": "faqm027", "code": "fAQM027"}, {"id": "faqm027.1", "code": "fAQM027.1"},
        ])
        self.assertEqual({entry["code"]: entry["sequence"] for entry in initial["oligos"]},
                         {"oAQM001": None, "EXT_002": None})
        self.call("save_table", kind="oligo", revision=self.call("catalog")["revision"],
                  changes={"oaqm001": {overhang: "ACAC", annealing: "AgTC"}})
        updated = self.call("tm_catalog")["tmCatalog"]
        self.assertEqual({entry["code"]: entry["sequence"] for entry in updated["oligos"]},
                         {"oAQM001": "agtc", "EXT_002": None})

    def test_create_fragment_from_calculation_assigns_ids_and_populates_metadata(self):
        self.import_rows()
        annealing = OLIGO_SEQUENCE_PARTS[1]
        forward, reverse = "GC" * 18, "CG" * 20
        self.call("save_table", kind="oligo", revision=self.call("catalog")["revision"],
                  changes={"oaqm001": {annealing: forward, "Cut Site": "BsaI"},
                           "ext_002": {annealing: reverse, "Cut Site": "BsmBI"}})
        payload = {"profile": "superfi", "forward": forward, "reverse": reverse, "concentration": "0.5"}
        fields = {"F-Primer": "oaqm001", "R-Primer": "EXT_002", "Template": "Unregistered template",
                  "Buffer": "High GC Buffer"}
        revision = self.call("catalog")["revision"]
        with self.assertRaisesRegex(ValueError, "changed"):
            self.call("create_tm_fragment", tm={**payload, "forward": forward + "GC"}, fields=fields)
        with self.assertRaisesRegex(ValueError, "gap"):
            self.call("create_tm_fragment", tm={**payload, "forward": "ACGTACGT"}, fields=fields)
        with self.assertRaisesRegex(ValueError, "positive whole fragment length"):
            self.call("create_tm_fragment", tm=payload, fields={**fields, "Expected Length": "0"})
        self.assertEqual(self.call("catalog")["revision"], revision)
        self.assertIn("High GC Buffer", self.call("tm_catalog")["tmCatalog"]["bufferChoices"])
        for number, length, seconds in ((28, "1000", "30"), (29, "1001", "31"), (30, "1251", "38")):
            with self.subTest(length=length):
                created = self.call("create_tm_fragment", tm=payload, fields={**fields, "Expected Length": length})
                self.assertEqual(created["selectedID"], f"faqm{number:03d}")
                detail = self.call("detail", id=created["selectedID"])["detail"]
                stored = {field["id"]: field["value"] for field in detail["fields"]}
                expected = {
                    "Fragment Code": f"fAQM{number:03d}", "Fragment Number": str(number),
                    "Primers (F, R)": "oAQM001, EXT_002", "Restriction Sites": "BsaI, BsmBI",
                    "Polymerase": "Platinum SuperFi", "Tm": "72.0", "Notes": "2-step PCR",
                    "Template": "Unregistered template", "Buffer": "High GC Buffer",
                    "Expected Length": length, "Extension Time (s)": seconds,
                }
                self.assertEqual({name: stored[name] for name in expected}, expected)
                self.assertEqual(self.call("tm_fragment", id=created["selectedID"])["tmFragment"]["profile"], "superfi")

    def test_workbook_export_preserves_template_layout_and_writes_current_typed_values(self):
        source = load_workbook(self.workbook)
        pcr = source["PCR Catalog"]
        pcr.freeze_panes = "C2"
        pcr["K3"].font = Font(bold=True)
        pcr["Q3"].number_format = "mm/dd/yy"
        pcr.add_table(Table(displayName="FragmentTable", ref="A1:R3"))
        buffer_options = DataValidation(type="list", formula1='"Buffer,ReadyMix,TWIST"')
        buffer_options.add("K2:K3")
        pcr.add_data_validation(buffer_options)
        source["-20C Plasmid Catalog"]["E2"] = "Keep this template note."
        source.save(self.workbook)
        self.addCleanup(source.close)
        original_bytes = self.workbook.read_bytes()
        self.import_rows()
        self.call("save_table", kind="pcr", revision=self.call("catalog")["revision"],
                  changes={"faqm027.1": {"Buffer": "High GC Buffer", "Tm": "60.9"}})
        self.call("create_table", kind="pcr", revision=self.call("catalog")["revision"],
                  fields={"Fragment Code": "fAQM028", "Expected Length": "1501", "Extension Time (s)": "46",
                          "Buffer": "High GC Buffer", "Date": "2026-11-21", "Notes": "=literal note"})
        self.call("save_table", kind="oligo", revision=self.call("catalog")["revision"],
                  changes={"oaqm001": dict(zip(OLIGO_SEQUENCE_PARTS, ("PREFIX", "Suffix")))})
        revision = self.call("catalog")["revision"]

        exported = self.call("export_workbook")["workbookExport"]
        self.assertEqual(exported["filename"], "fixture_export.xlsx")
        self.assertEqual(exported["rowCount"], 9)
        self.assertEqual(exported["sheetCount"], 6)
        result = load_workbook(io.BytesIO(base64.b64decode(exported["data"])), rich_text=True)
        self.addCleanup(result.close)
        self.assertEqual(result.sheetnames, source.sheetnames)
        self.assertEqual(result["-20C Plasmid Catalog"]["E2"].value, "Keep this template note.")
        pcr = result["PCR Catalog"]
        self.assertEqual(tuple(cell.value for cell in pcr[1]), CATALOGS["pcr"].fields)
        self.assertEqual(pcr.freeze_panes, "C2")
        self.assertEqual(pcr.tables["FragmentTable"].ref, "A1:R4")
        self.assertIn("K4", pcr.data_validations.dataValidation[0])
        self.assertIn("High GC Buffer", pcr.data_validations.dataValidation[0].formula1)
        self.assertEqual((pcr["B2"].value, pcr["K2"].value, pcr["L2"].value),
                         ("fAQM027.1", "High GC Buffer", 60.9))
        self.assertEqual((pcr["B4"].value, pcr["M4"].value, pcr["N4"].value), ("fAQM028", 1501, 46))
        self.assertTrue(pcr["K4"].font.bold)
        self.assertEqual(pcr["Q4"].value, datetime(2026, 11, 21))
        self.assertEqual((pcr["R4"].value, pcr["R4"].data_type), ("=literal note", "s"))
        oligo = result["Oligo-Primers Catalog"]
        self.assertEqual(oligo["D1"].value, OLIGO_SEQUENCE)
        self.assertEqual(str(oligo["D2"].value), "PREFIXsuffix")
        self.assertTrue(oligo["D2"].value[-1].font.b)
        self.assertEqual(self.call("catalog")["revision"], revision)
        self.assertEqual(self.workbook.read_bytes(), original_bytes)

    def test_manual_links_persist_and_export_to_workbook_columns(self):
        self.import_rows()
        record = self.call("detail", id="aaqm013.1")["detail"]
        with self.assertRaisesRegex(ValueError, "appropriate category"):
            self.call("link", id=record["id"], revision=record["revision"],
                      relation="assembly:Fragment Numbers (PCR)", relatedID="oaqm001")
        self.call("link", id=record["id"], revision=record["revision"],
                  relation="assembly:Fragment Numbers (PCR)", relatedID="faqm027")
        self.import_rows()
        record = self.call("detail", id="aaqm013.1")["detail"]
        self.assertIn("faqm027", {link["source"] for tier in record["upstream"] for link in tier["links"]})
        response = self.call("export", id="paqm013", includeSheet=True)["export"]
        self.assertEqual(response["sheet"], "Assembly Catalog")
        data = list(csv.DictReader(io.StringIO(response["csv"])))
        self.assertEqual(response["rowCount"], 1)
        self.assertEqual(list(data[0]), list(CATALOGS["assembly"].fields))
        self.assertEqual(data[0]["Fragment Numbers (PCR)"], "27.1, 27")
        self.assertEqual(data[0]["Plasmid Code"], "pAQM013")

    def test_confirmed_import_checks_workbook_and_library_revisions(self):
        plan = self.call("review_import", path=str(self.workbook))["importReview"]
        self.call("save", revision=0, kind="project",
                  fields={"Project Code": "projAQM022", "Project Name": "Local", "Notes": "=unsafe formula"})
        with self.assertRaisesRegex(ValueError, "library changed"):
            self.call("import", token=plan["token"])
        self.assertIn("'=unsafe formula", self.call("export", id="projaqm022")["export"]["tsv"])
        plan = self.call("review_import", path=str(self.workbook))["importReview"]
        self.workbook.write_bytes(self.workbook.read_bytes() + b"changed")
        with self.assertRaisesRegex(ValueError, "workbook changed"):
            self.call("import", token=plan["token"])
