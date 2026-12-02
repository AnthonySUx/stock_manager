#!/usr/bin/env python3
"""Refresh recipe ingredient metadata in an explicitly configured database."""

from __future__ import annotations

import argparse
import os
import sys
from collections import Counter
from pathlib import Path

# Support invocation as a script as well as python -m scripts.backfill_ingredient_concepts.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from sqlalchemy import create_engine, or_, select  # noqa: E402
from sqlalchemy.orm import Session, sessionmaker  # noqa: E402

from stock_manager.api.ingredient_lexicon import get_lexicon, ingredient_fields  # noqa: E402


def backfill(db: Session, *, dry_run: bool, batch_size: int = 500) -> dict:
    """Update one locked batch at a time; successfully committed batches are retry-safe."""
    from stock_manager.api.models import Recipe, RecipeIngredient

    version = get_lexicon().version
    last_id = 0
    total = matched = 0
    unmatched: Counter[str] = Counter()
    while True:
        query = (
            select(RecipeIngredient, Recipe.source_path)
            .join(Recipe, Recipe.id == RecipeIngredient.recipe_id)
            .where(
                RecipeIngredient.id > last_id,
                or_(
                    RecipeIngredient.concept_id.is_(None),
                    RecipeIngredient.lexicon_version.is_(None),
                    RecipeIngredient.lexicon_version != version,
                ),
            )
            .order_by(RecipeIngredient.id)
            .limit(batch_size)
        )
        if not dry_run:
            query = query.with_for_update()
        rows = db.execute(query).all()
        if not rows:
            break
        for ingredient, source_path in rows:
            values = ingredient_fields(ingredient.ingredient_name, recipe_path=source_path)
            total += 1
            if values["concept_id"] is None:
                unmatched[ingredient.ingredient_name] += 1
            else:
                matched += 1
            if not dry_run:
                for field, value in values.items():
                    setattr(ingredient, field, value)
            last_id = ingredient.id
        if not dry_run:
            db.commit()
    frequent = sorted(unmatched.items(), key=lambda item: (-item[1], item[0]))
    return {"total": total, "matched": matched, "unmatched": total - matched, "top_unmatched": frequent[:20]}


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db-url", default=os.environ.get("DATABASE_URL"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    if not args.db_url:
        parser.error("provide --db-url or set DATABASE_URL")
    engine = create_engine(args.db_url, pool_pre_ping=True)
    try:
        session = sessionmaker(bind=engine, info={"space_bypass": True})
        with session() as db:
            result = backfill(db, dry_run=args.dry_run)
    finally:
        engine.dispose()
    print(f"Rows: {result['total']}; matched: {result['matched']}; unmatched: {result['unmatched']}")
    for name, count in result["top_unmatched"]:
        print(f"{count}\t{name}")


if __name__ == "__main__":
    main()
