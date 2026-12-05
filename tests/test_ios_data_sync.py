"""The iOS targets must bundle exact copies of shared data and fixtures."""

import json

import pytest

from scripts.sync_ios_data import COPIES, ROOT
from scripts.translate_howtocook import localize_amount


@pytest.mark.parametrize(("source", "bundled"), COPIES)
def test_ios_data_matches_source(source, bundled):
    assert (ROOT / bundled).read_bytes() == (ROOT / source).read_bytes(), (
        "Run python -m scripts.sync_ios_data"
    )


def test_recipe_translation_uses_conversion_fields_instead_of_display_fields():
    table = json.loads((ROOT / "stock_manager/data/recipe_units.json").read_text())

    for locale in ("ja", "en"):
        assert localize_amount("1.5", "斤", locale, table) == ("750", "g")
        assert localize_amount("1/2-2", "两", locale, table) == ("25-100", "g")
        assert localize_amount(None, "两", locale, table) == (None, "两")
    assert localize_amount("2", "枚", "en", table) == ("2", "sheet")
    assert localize_amount("2", "pcs", "en", table) == ("2", "pc")
