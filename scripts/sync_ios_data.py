"""Copy shared tables and generated parity fixtures into the iOS targets."""

from pathlib import Path
from shutil import copyfile

ROOT = Path(__file__).resolve().parents[1]
COPIES = (
    ("stock_manager/data/recipe_units.json", "ios/StockManager/Resources/recipe_units.json"),
    (
        "stock_manager/data/ingredient_lexicon.json",
        "ios/StockManager/Resources/ingredient_lexicon.json",
    ),
    ("tests/fixtures/lexicon_cases.json", "ios/StockManagerTests/Fixtures/lexicon_cases.json"),
)


def main() -> None:
    for source, destination in COPIES:
        target = ROOT / destination
        target.parent.mkdir(parents=True, exist_ok=True)
        copyfile(ROOT / source, target)


if __name__ == "__main__":
    main()
