"""Library Hub workbook parsing, relationship review, and local persistence."""

import csv
import io
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest

from openpyxl import Workbook

from library_catalog import CATALOGS, read_workbook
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
            "oligo": [{"Oligo Code": "oAQM001", "Benchling Name": "Primer one", "Project Code": "projAQM00R"},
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
            "stock": [{"Box": 1, "Position": 7, "Plasmid": "Fixture product"}, {"Box": 1, "Position": 8}],
        }
        for kind, rows in self.catalog_rows.items():
            spec = CATALOGS[kind]
            sheet = workbook.create_sheet(spec.sheet)
            sheet.append(spec.fields)
            for row in rows:
                sheet.append([row.get(key) for key in spec.fields])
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

    def test_preserves_revision_ids_and_typed_relationships(self):
        rows, notices = read_workbook(self.workbook)
        self.assertEqual(notices, [])
        self.assertEqual(len(rows), 9)
        original = self.workbook.read_bytes()
        self.import_rows()
        strain = self.call("detail", id="saqm001")["detail"]
        upstream = {edge["source"] for tier in strain["upstream"] for edge in tier["links"]}
        self.assertTrue({"paqm013", "aaqm013.1", "faqm027.1", "oaqm001", "ext_002"} <= upstream)
        self.assertNotIn("faqm027", upstream)
        self.assertTrue(self.call("detail", id="faqm027")["detail"]["issues"])
        plasmid = self.call("detail", id="paqm013")["detail"]
        self.assertTrue(plasmid["diagram"]["path"].endswith("product.svg"))
        self.assertTrue(any(edge["label"] == "Freezer stock" for edge in plasmid["related"]))
        self.assertEqual(self.workbook.read_bytes(), original)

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
