"""The desktop batch request uses a subset of the current display selection."""

from types import SimpleNamespace
import unittest

from plot_engine import PlotEditorError, apply_batch_appearance


class DesktopPlotAppearanceTests(unittest.TestCase):
    def setUp(self):
        ids = ["selected", "other", "hidden"]
        self.plot = SimpleNamespace(recipe={
            "conditions": [{"id": identity} for identity in ids],
            "series": [{"mark": "line", "condition_id": identity} for identity in ids],
        })
        self.fields = {
            "included_conditions": ids[:2],
            "condition_styles": {
                "selected": "#112233 | -- | o",
                "other": "#223344 | : | s",
                "hidden": "#334455 | - | none",
            },
            "standard_error_colors": {"selected": "#445566"},
            "master_visual_override": "",
            "series": "{}",
        }

    def test_selected_property_can_be_applied_again_without_replacing_other_settings(self):
        first = apply_batch_appearance(self.plot, self.fields, ["selected"], {"color": "#abcdef"})
        second = apply_batch_appearance(self.plot, first.fields, ["selected"], {"color": "#123456"})
        self.assertEqual(first.changed_conditions, ("selected",))
        self.assertEqual(first.fields["condition_styles"]["selected"], "#abcdef | -- | o")
        self.assertEqual(second.fields, {**self.fields, "condition_styles": {
            **self.fields["condition_styles"], "selected": "#123456 | -- | o",
        }})
        reverted = apply_batch_appearance(self.plot, second.fields, ["selected"], {"color": "#112233"})
        self.assertEqual(reverted.fields, self.fields)

    def test_batch_rejects_hidden_conditions_and_multiple_properties(self):
        for targets, changes in (
            (["selected", "hidden"], {"color": "#abcdef"}),
            (["selected"], {"color": "#abcdef", "marker": "D"}),
            ([], {"color": "#abcdef"}),
        ):
            with self.subTest(targets=targets, changes=changes), self.assertRaises(PlotEditorError):
                apply_batch_appearance(self.plot, self.fields, targets, changes)
