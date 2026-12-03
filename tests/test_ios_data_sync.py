"""The iOS app must bundle the exact server unit table."""

import json

from scripts.sync_ios_data import ROOT
from scripts.translate_howtocook import localize_amount


def test_ios_recipe_units_match_the_server_data():
    source = ROOT / "stock_manager/data/recipe_units.json"
    bundled = ROOT / "ios/StockManager/Resources/recipe_units.json"

    assert bundled.read_bytes() == source.read_bytes(), "Run python -m scripts.sync_ios_data"


def test_recipe_translation_uses_conversion_fields_instead_of_display_fields():
    table = json.loads((ROOT / "stock_manager/data/recipe_units.json").read_text())

    for locale in ("ja", "en"):
        assert localize_amount("1.5", "斤", locale, table) == ("750", "g")
        assert localize_amount("1/2-2", "两", locale, table) == ("25-100", "g")
        assert localize_amount(None, "两", locale, table) == (None, "两")
    assert localize_amount("2", "枚", "en", table) == ("2", "sheet")
    assert localize_amount("2", "pcs", "en", table) == ("2", "pc")
