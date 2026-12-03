"""Prepare HowToCook translations from a local Markdown checkout."""
import argparse
import asyncio
from collections import Counter
from fractions import Fraction
import json
from pathlib import Path
import re
from unicodedata import normalize

from pydantic import BaseModel, ConfigDict, ValidationError

from scripts.import_howtocook import _load_overrides, _recipe_files, parse_recipe_md
from stock_manager.api import ai_client
from stock_manager.api.ingredient_lexicon import get_lexicon
from stock_manager.api.recipe_translations import ROOT, Text, TranslationFile, load_file

UNIT_FILE = ROOT.parent / "recipe_units.json"
DIGITS = re.compile(r"\d+(?:\.\d+)?")
HAN = re.compile(r"[\u3400-\u9fff\U00020000-\U000323af]")
KANA = re.compile(r"[\u3041-\u3096\u30a1-\u30fa\uff66-\uff9d]")


class Reply(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    title: Text
    steps: list[Text]
    names: dict[str, Text]


def localize_amount(quantity, unit, locale, table):
    quantity = table["quantities"].get(quantity, quantity)
    if isinstance(quantity, dict):
        quantity = quantity[locale]
    rule = table["units"].get(unit)
    if not rule:
        return quantity, unit
    if factor := rule.get("factor"):
        if not quantity:
            return quantity, unit
        try:
            values = []
            for part in quantity.split("-"):
                number = sum(Fraction(token) for token in part.split()) * factor
                values.append(str(number))
            quantity = "-".join(values)
        except (ValueError, ZeroDivisionError):
            return quantity, unit
    return quantity, rule[locale]


def build_request(recipe, locale, lexicon, table):
    glossary, names = {}, {}
    ingredients = {}
    for index, row in enumerate(recipe["ingredients"]):
        key = str(index)
        name = row["ingredient_name"]
        names[key] = name
        match = lexicon.resolve(name, recipe_path=recipe["recipe_path"], locale="zh-CN")
        if match is not None:
            # A base term only: the source name may add a qualifier the concept drops
            # (开水 is boiling water, 孜然粒 cumin seeds), so the model still names it.
            concept = lexicon.concepts[match.concept_id]
            form = next((item for item in concept.forms if item.id == match.form_id), None)
            glossary[key] = form.names[locale][0] if form else concept.names[locale].name
        quantity, unit = localize_amount(row["quantity"], row["unit"], locale, table)
        ingredients[key] = {"name": name, "quantity": quantity, "unit": unit}
    system = (
        f"Translate this home recipe to {'Japanese' if locale == 'ja' else 'English'}. "
        "Use concise dictionary-form instructions such as 〜を切る in Japanese, or English imperatives. "
        "Keep each step in order and keep its numbers, times and temperatures. "
        "Ingredient measurements are already localized for reference. "
        "Translate every ingredient name in names_to_translate. The glossary gives the standard base term "
        "for some of them; use it as the head noun, but keep every qualifier in the Chinese name, such as "
        "boiling or cooled boiled water, seeds versus ground spice, lean, unsalted, crushed, frozen, baby. "
        "Use the same ingredient names in the steps. "
        "English ingredient unit labels are singular (box, cup, slice, clove); use natural grammar in step prose. "
        "Do not include quantities or units in ingredient names. Return only JSON with title, steps, and names. "
        "The names object must have exactly the keys in names_to_translate."
    )
    payload = {
        "title": recipe["title"], "steps": [row["instruction"] for row in recipe["steps"]],
        "ingredients": ingredients, "glossary": glossary, "names_to_translate": names,
    }
    return system, json.dumps(payload, ensure_ascii=False), names


def check_reply(reply, recipe, locale, names):
    if len(reply.steps) != len(recipe["steps"]):
        raise ValueError("steps: count differs from source")
    if reply.names.keys() != names.keys():
        raise ValueError("names: expected exactly the ingredient keys")
    pairs = [
        ("title", recipe["title"], reply.title),
        *((f"steps.{i}", step["instruction"], value)
          for i, (step, value) in enumerate(zip(recipe["steps"], reply.steps))),
        *((f"names.{key}", value, reply.names[key]) for key, value in names.items()),
    ]
    for field, original, translated in pairs:
        source = Counter(DIGITS.findall(normalize("NFKC", original)))
        result = Counter(DIGITS.findall(normalize("NFKC", translated)))
        if source - result:
            raise ValueError(f"{field}: missing source numbers")
        if locale == "en" and HAN.search(translated):
            raise ValueError(f"{field}: English text contains Han characters")
    if locale == "ja" and not any(KANA.search(value) for value in [reply.title, *reply.steps]):
        raise ValueError("Japanese title and steps contain no kana")


def make_document(reply, recipe, locale, table, lexicon_version):
    rows = []
    names = reply.names
    for index, row in enumerate(recipe["ingredients"]):
        quantity, unit = localize_amount(row["quantity"], row["unit"], locale, table)
        rows.append({"source_name": row["ingredient_name"], "name": names[str(index)],
                     "quantity": quantity, "unit": unit})
    document = TranslationFile(
        source_path=recipe["recipe_path"], source_sha256=recipe["source_sha256"], locale=locale,
        translator=f"ai:{ai_client.get_config().model}", reviewed=False, lexicon_version=lexicon_version,
        title=reply.title, steps=reply.steps, ingredients=rows,
    )
    document.check_alignment(recipe["steps"], (row["ingredient_name"] for row in recipe["ingredients"]))
    return document


async def translate_recipe(recipe, locale, request, table, lexicon_version):
    system, user, names = request
    problem = ""
    for _ in range(2):
        try:
            raw = await ai_client.chat_json(system, user + problem, label="translate_howtocook")
            reply = Reply.model_validate(raw)
            check_reply(reply, recipe, locale, names)
            return make_document(reply, recipe, locale, table, lexicon_version)
        except ValidationError as exc:
            fields = ", ".join(".".join(map(str, err["loc"])) or "<reply>" for err in exc.errors())
            issue = f"invalid fields: {fields}"
        except ValueError as exc:
            issue = str(exc)
        except ai_client.AIError as exc:
            issue = exc.code
        problem = f"\nCorrect this validation error in your next complete reply: {issue}"
    raise ValueError(issue)


def destination(root, locale, source_path):
    return root / locale / Path(source_path).with_suffix(".json")


def should_skip(path, sha, force):
    if not path.exists():
        return False
    document = load_file(path)
    return document.translator == "human" or (document.source_sha256 == sha and not force)


async def run(args):
    table = json.loads(UNIT_FILE.read_text(encoding="utf-8"))
    lexicon = get_lexicon()
    overrides = _load_overrides()
    files = {path.relative_to(args.source).as_posix(): path for path in _recipe_files(args.source)}
    missing = sorted(set(args.only or ()) - files.keys())
    if missing:
        raise ValueError(f"unknown source paths: {', '.join(missing)}")
    selected = [path for path in files if not args.only or path in args.only][:args.limit]
    counts = Counter(success=0, skipped=0, failed=0)
    unknown_units = set()
    recipes_to_translate = set()
    jobs = input_chars = output_chars = 0
    for source_path in selected:
        recipe = parse_recipe_md(str(files[source_path]), overrides.get(source_path), recipe_path=source_path)
        unknown_units.update(row["unit"] for row in recipe["ingredients"]
                             if row["unit"] and row["unit"] not in table["units"])
        for locale in dict.fromkeys(args.locale):
            path = destination(args.out, locale, source_path)
            try:
                if should_skip(path, recipe["source_sha256"], args.force):
                    counts["skipped"] += 1
                    continue
                request = build_request(recipe, locale, lexicon, table)
                if args.dry_run:
                    recipes_to_translate.add(source_path)
                    jobs += 1
                    input_chars += len(request[0]) + len(request[1])
                    output_chars += len(json.dumps(
                        {"title": recipe["title"], "steps": [row["instruction"] for row in recipe["steps"]],
                         "names": request[2]}, ensure_ascii=False,
                    ))
                    continue
                document = await translate_recipe(recipe, locale, request, table, lexicon.version)
                if should_skip(path, recipe["source_sha256"], args.force):
                    counts["skipped"] += 1
                    continue
                path.parent.mkdir(parents=True, exist_ok=True)
                temporary = path.with_suffix(".json.tmp")
                temporary.write_text(document.model_dump_json(indent=2) + "\n", encoding="utf-8")
                temporary.replace(path)
                counts["success"] += 1
            except (OSError, ValueError) as exc:
                counts["failed"] += 1
                print(f"{locale}/{source_path}: {exc}")
    if args.dry_run:
        print(f"scanned={len(selected)} recipes={len(recipes_to_translate)} jobs={jobs} input_tokens~{(input_chars + 1) // 2} "
              f"output_tokens~{(output_chars + 1) // 2} (2 characters/token; output uses source text and JSON overhead)")
    print("unknown_units=" + (", ".join(sorted(unknown_units)) or "(none)"))
    print(" ".join(f"{key}={value}" for key, value in counts.items()))
    return int(bool(counts["failed"]))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path.home() / "StockManagerLocal" / "HowToCook")
    parser.add_argument("--locale", action="append", choices=("ja", "en"), required=True)
    parser.add_argument("--only", action="append")
    parser.add_argument("--limit", type=int)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--out", type=Path, default=ROOT)
    args = parser.parse_args(argv)
    if args.limit is not None and args.limit < 0:
        parser.error("--limit must be nonnegative")
    try:
        return asyncio.run(run(args))
    except (OSError, ValueError, RuntimeError) as exc:
        parser.exit(1, f"{exc}\n")


if __name__ == "__main__":
    raise SystemExit(main())
