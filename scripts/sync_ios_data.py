"""Copy the shared recipe-unit table into the iOS app bundle sources."""

from pathlib import Path
from shutil import copyfile

ROOT = Path(__file__).resolve().parents[1]


def main() -> None:
    source = ROOT / "stock_manager/data/recipe_units.json"
    destination = ROOT / "ios/StockManager/Resources/recipe_units.json"
    destination.parent.mkdir(parents=True, exist_ok=True)
    copyfile(source, destination)


if __name__ == "__main__":
    main()
