"""Publish checked-in HowToCook translation JSON into a database."""
import argparse
import os
from collections import Counter
from pathlib import Path

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session, selectinload

from stock_manager.api.models import Recipe, RecipeTranslation
from stock_manager.api.recipe_translations import ROOT, load_file, ordered_ingredients


def sync(db: Session, root: Path = ROOT, *, dry_run: bool = False) -> Counter:
    counts = Counter(files=0, written=0, stale=0, missing=0, unchanged=0)
    files = []
    for path in sorted(root.rglob("*.json")):
        document = load_file(path)
        if path.relative_to(root) != document.relative_path():
            raise ValueError(f"{path}: locale/source_path do not match the filename")
        files.append((path, document))
    counts["files"] = len(files)
    if not files:
        return counts
    recipes = {
        recipe.source_path: recipe for recipe in db.scalars(
            select(Recipe).options(selectinload(Recipe.ingredients), selectinload(Recipe.steps)).where(
                Recipe.space_id.is_(None), Recipe.source_type == "howtocook",
                Recipe.source_path.in_({doc.source_path for _, doc in files}),
            )
        )
    }
    existing = {
        (row.recipe_id, row.locale): row for row in db.scalars(
            select(RecipeTranslation).where(RecipeTranslation.recipe_id.in_([r.id for r in recipes.values()]))
        )
    }
    changes = []
    for path, doc in files:
        recipe = recipes.get(doc.source_path)
        if recipe is None:
            counts["missing"] += 1
            continue
        if recipe.source_sha256 != doc.source_sha256:
            counts["stale"] += 1
            continue
        try:
            doc.check_alignment(recipe.steps, (row.ingredient_name for row in ordered_ingredients(recipe.ingredients)))
        except ValueError as exc:
            raise ValueError(f"{path}: {exc}") from None
        fields = doc.model_dump(exclude={"source_path", "locale"})
        row = existing.get((recipe.id, doc.locale))
        if row is not None and all(getattr(row, key) == value for key, value in fields.items()):
            counts["unchanged"] += 1
            continue
        counts["written"] += 1
        changes.append((recipe.id, doc.locale, row, fields))
    if not dry_run:
        for recipe_id, locale, row, fields in changes:
            if row is None:
                db.add(RecipeTranslation(recipe_id=recipe_id, locale=locale, **fields))
            else:
                for key, value in fields.items():
                    setattr(row, key, value)
        db.commit()
    return counts


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db-url", default=os.environ.get("DATABASE_URL"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    if not args.db_url:
        parser.error("pass --db-url or set DATABASE_URL")
    engine = create_engine(args.db_url, hide_parameters=True)
    try:
        with Session(engine) as db:
            counts = sync(db, dry_run=args.dry_run)
    except ValueError as exc:
        parser.exit(1, f"{exc}\n")
    finally:
        engine.dispose()
    if args.dry_run:
        counts["would_write"] = counts["written"]
        counts["written"] = 0
    print(" ".join(f"{key}={value}" for key, value in counts.items()))


if __name__ == "__main__":
    main()
