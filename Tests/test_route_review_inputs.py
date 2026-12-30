import importlib.util
import json
import sqlite3
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location(
    "prepare_route_review_inputs", ROOT / "data-pipeline/route_catalog/prepare_route_review_inputs.py")
prepare_inputs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(prepare_inputs)


class RouteReviewInputTests(unittest.TestCase):
    def test_recipe_batches_beyond_first_sixty_inventory_rows_are_reviewed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            draft = root / "draft"
            draft.mkdir()
            with sqlite3.connect(draft / "routes.sqlite") as db:
                db.execute(
                    "CREATE TABLE routes (id TEXT, name TEXT, trip_type TEXT, distance_m REAL, "
                    "gain_m REAL, loss_m REAL, geometry_json TEXT, profile_json TEXT, "
                    "recipe_json TEXT, warnings_json TEXT)")
            (draft / "review.json").write_text(json.dumps({"exceptions": []}))

            inventory_routes = [{"name": f"Inventory {index}", "rank": index} for index in range(1, 61)]
            supplemental = {
                "id": "supplemental-route",
                "name": "Supplemental Route",
                "tripType": "out-and-back",
                "anchors": [],
                "reference": {},
                "notes": "",
            }
            payload = {
                "inventory": {"routes": inventory_routes, "summary": "", "warnings": []},
                "recipeBatches": [
                    {"batch": 7, "routeRecipes": [supplemental], "rejectedRoutes": [], "notes": ""},
                ],
            }
            output = root / "out"
            manifest = prepare_inputs.prepare_region("region-test", payload, draft, output)
            self.assertEqual(manifest["totals"]["candidates"], 1)
            batch_path = output / "region-test" / "batch-7.json"
            self.assertTrue(batch_path.is_file())
            batch = json.loads(batch_path.read_text())
            self.assertEqual(batch["inventoryCandidates"], [])
            self.assertEqual([item["id"] for item in batch["candidates"]], ["supplemental-route"])
            self.assertEqual(batch["candidates"][0]["status"], "not-drafted")


if __name__ == "__main__":
    unittest.main()
