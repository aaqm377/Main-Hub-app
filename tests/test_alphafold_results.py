import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile

from alphafold_results import read_alphafold_result


class AlphaFoldResultTests(unittest.TestCase):
    def test_result_pairs_each_model_with_its_own_scores_and_pae(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "renamed.zip"
            prefix = "result/fold_example"
            with ZipFile(path, "w") as archive:
                archive.writestr(f"{prefix}_job_request.json", json.dumps([{
                    "name": "Example", "modelSeeds": [123],
                    "sequences": [{"proteinChain": {"sequence": "AA", "count": 2}}],
                }]))
                for rank, ptm in [(2, 0.7), (0, 0.9)]:
                    archive.writestr(f"{prefix}_model_{rank}.cif", f"data_model_{rank}")
                    archive.writestr(f"{prefix}_summary_confidences_{rank}.json", json.dumps({"ptm": ptm}))
                    archive.writestr(f"{prefix}_full_data_{rank}.json", json.dumps({
                        "pae": [[0, rank + 1], [rank + 2, 0]],
                        "token_chain_ids": ["A", "B"], "token_res_ids": [1, 1],
                        "contact_probs": [[0, 0], [0, 0]],
                    }))

            result = read_alphafold_result(path)["alphafoldResult"]
            self.assertEqual(result["ranks"], [0, 2])
            self.assertEqual(result["seeds"], ["123"])
            self.assertEqual(result["entities"][0]["count"], 2)
            model = read_alphafold_result(path, 2)["alphafoldModel"]
            self.assertEqual(model["cif"], "data_model_2")
            self.assertEqual(model["confidence"]["ptm"], 0.7)
            expected = {"pae": [[0, 3], [4, 0]], "token_chain_ids": ["A", "B"], "token_res_ids": [1, 1]}
            self.assertEqual(json.loads(model["paeJSON"]), expected)

    def test_structure_only_archive_has_an_empty_confidence_payload(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "result.zip"
            with ZipFile(path, "w") as archive:
                archive.writestr("example_model_0.cif", "data_example")
            model = read_alphafold_result(path, 0)["alphafoldModel"]
            self.assertEqual(model["confidence"], {})
            self.assertEqual(json.loads(model["paeJSON"]), {})

    def test_refuses_ambiguous_jobs_and_mismatched_pae(self):
        with TemporaryDirectory() as folder:
            path = Path(folder) / "result.zip"
            with ZipFile(path, "w") as archive:
                archive.writestr("first_model_0.cif", "data_first")
                archive.writestr("second_model_0.cif", "data_second")
            with self.assertRaisesRegex(ValueError, "one AlphaFold Server result"):
                read_alphafold_result(path)
            with ZipFile(path, "w") as archive:
                archive.writestr("first_model_0.cif", "data_first")
                archive.writestr("first_full_data_0.json", json.dumps({
                    "pae": [[1, 2]], "token_chain_ids": ["A"], "token_res_ids": [1],
                }))
            with self.assertRaisesRegex(ValueError, "does not match"):
                read_alphafold_result(path, 0)
