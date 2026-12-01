import tempfile
import unittest
from pathlib import Path

from library_catalog import make_entity
from library_engine import LibrarySession
from reaction_tools import TABLES, pcr_metadata, reaction_table


class ReactionToolsTests(unittest.TestCase):
    def test_table_coverage_and_master_mix_recalculation(self):
        self.assertEqual(len(TABLES), 8)
        for tool, total_row, per_sample, batch in (
            ("phusion", 11, "50.00", "165.00"),
            ("taq", 10, "25.00", "82.50"),
        ):
            with self.subTest(tool=tool):
                values = reaction_table(tool, {"D4": "3"})["values"]
                self.assertEqual(values["D4"], "3")
                self.assertEqual(values[f"B{total_row}"], per_sample)
                self.assertEqual(values[f"C{total_row}"], batch)
        self.assertEqual(reaction_table("phusion", {"D4": ""})["values"]["C11"], "")
        for tool in ("dpni_mix", "dpni_digest"):
            self.assertEqual(reaction_table(tool)["inputs"], {})

    def test_assembly_ratio_and_active_insert_count_drive_totals(self):
        for tool in ("gibson", "golden_gate"):
            with self.subTest(tool=tool):
                inputs = {
                    "I4": "2", "C3": "1000", "F3": "100", "D3": "20",
                    "C4": "500", "F4": "100", "ratio4": "3",
                    "C5": "500", "F5": "100", "ratio5": "2",
                }
                first = reaction_table(tool, inputs)
                second = reaction_table(tool, inputs, insert_count=2)
                self.assertEqual(len(first["rows"]), 2)
                self.assertEqual(len(second["rows"]), 3)
                self.assertEqual(first["values"]["D4"], "60")
                self.assertEqual(second["values"]["D5"], "40")
                self.assertEqual(first["values"]["G12"], "0.33")
                self.assertEqual(second["values"]["G12"], "0.46")
                self.assertEqual(second["values"]["H12"], "1.00")
                manual = reaction_table(tool, {**inputs, "D4": "80"})
                self.assertEqual(manual["values"]["ratio4"], "4")
        self.assertTrue(reaction_table("gibson")["notes"])

    def test_missing_fragment_stock_leaves_assembly_total_unavailable(self):
        table = reaction_table("gibson", {"A4": "4 · fAQM004", "F4": ""})
        self.assertIn("stock concentration (ng/µL)", table["issues"][0])
        self.assertEqual(table["values"]["G12"], "")
        self.assertEqual(table["values"]["G13"], "")

    def test_golden_gate_needs_length_when_worksheet_only_has_fragment_and_stock(self):
        missing = reaction_table("golden_gate")
        self.assertIn("length (bp)", missing["issues"][0])
        self.assertEqual(missing["values"]["G12"], "")

        filled = reaction_table("golden_gate", {"C4": "159"})
        self.assertEqual(filled["issues"], [])
        self.assertEqual(filled["values"]["G4"], "0.09")
        self.assertEqual(filled["values"]["G12"], "1.40")

    def test_touchdown_lands_on_terminal_and_caps_start_and_cycles(self):
        table = reaction_table("td_pcr", {"tm": "64.3", "length": "1550"})
        self.assertTrue(table["notes"])
        values = table["values"]
        self.assertEqual((values["A4"], values["C5"], values["C8"]), ("11×", "69.3", "59.3"))
        self.assertEqual((values["D6"], values["D9"]), ("47", "47"))
        self.assertEqual(
            reaction_table("td_pcr", {"tm": "64.3", "D6": "46.5", "D9": "30.1"})["values"]["D6"],
            "47",
        )
        self.assertEqual(
            pcr_metadata("pcr", {"H15": "63.4", "I16": "30.1"})["Extension Time (s)"],
            "31",
        )
        lower = reaction_table("td_pcr", {"tm": "55.4"})["values"]
        self.assertEqual((lower["A4"], lower["C5"], lower["C8"]), ("15×", "64.4", "50.4"))
        with self.assertRaisesRegex(ValueError, "1 °C steps"):
            pcr_metadata("td_pcr", {"C5": "70", "C8": "60.5", "D9": "30"})
        with self.assertRaisesRegex(ValueError, "valid temperature"):
            pcr_metadata("pcr", {"H15": "=H15", "I16": "30"})

    def test_updates_only_selected_fragment_and_checks_revision(self):
        with tempfile.TemporaryDirectory() as temp:
            library = LibrarySession(Path(temp), maps=lambda: ())
            with library.storage(write=True) as (database, revision, state):
                for index in (1, 2):
                    code = f"fAQM{index:03}"
                    state["imported"][code.casefold()] = make_entity("pcr", {
                        "Fragment Code": code, "Fragment Number": str(index),
                        "Expected Length": "1550", "Final Concentration (ng/µL)": "50",
                        "Tm": "60", "Extension Time (s)": "20", "Notes": "Preserve",
                    }, sheet="PCR Catalog", row=index + 2)
                library.save(database, revision, state)

            catalog = library.handle({"action": "reaction_catalog"})
            fragments = catalog["reactionCatalog"]["fragments"]
            self.assertEqual((fragments[0]["number"], fragments[0]["length"], fragments[0]["concentration"]),
                             ("1", "1550", "50"))
            request = {
                "action": "save_pcr_protocol", "kind": "pcr", "id": "faqm001",
                "fields": {"tm": "63.4", "length": "1550"}, "revision": catalog["revision"],
            }
            reply = library.handle(request)
            self.assertEqual(reply["revision"], catalog["revision"] + 1)
            with self.assertRaisesRegex(ValueError, "library changed"):
                library.handle(request)
            with library.storage() as (_, _, state):
                saved = state["local"]["faqm001"]
                self.assertEqual((saved["fields"]["Tm"], saved["fields"]["Extension Time (s)"]), ("63.4", "47"))
                self.assertEqual(saved["fields"]["Notes"], "Preserve")
                self.assertEqual((saved["sheet"], saved["row"]), ("PCR Catalog", 3))
                self.assertEqual(state["imported"]["faqm002"]["fields"]["Tm"], "60")


if __name__ == "__main__":
    unittest.main()
