# HowToCook recipe translations

The checked-in JSON files are the source of truth. The API serves a published
copy from the database. Japanese and English translations exist for all
imported dishes. They are machine translations and have not been reviewed by a person.

## Files and review

Store files under
`stock_manager/data/recipe_translations/<locale>/<source_path without .md>.json`.
For example, use `ja/dishes/vegetable_dish/皮蛋豆腐.json` for the Japanese
translation of `dishes/vegetable_dish/皮蛋豆腐.md`.

Each file contains `source_path`, `source_sha256` (SHA-256 of the original
Markdown bytes), `locale` (`ja` or `en`), `translator` (`human` or
`ai:<model>`), `reviewed`, `lexicon_version`, `title`, `steps` and
`ingredients`. Match steps one for one in step order. List ingredients in
source sort order and include `source_name`, `name`, `quantity` and `unit` in
each entry. Use JSON null when the quantity or unit is absent. An empty unit
string means only the number should be displayed.

To review a file, edit its title, steps or ingredient display fields, set
`translator` to `human`, and set `reviewed` to `true`. Check the source path,
hash and alignment against the current import. The generator always preserves
human files, including with `--force`. Publish the updated JSON with the sync
command below.

## Display and fallback

Recipe display resolves `?locale=`, then `Accept-Language`, then the household
default, then `zh-CN`. Explore also accepts its existing body locale as an
explicit preference. The existing locale rules for generated AI text still
apply to unrelated AI output. Localized recipe responses vary by
`Accept-Language`.

An English or Japanese response with a valid translation includes
`title_original` and `translation` (locale, machine and reviewed).
Translated ingredient rows include `source_name`. The translated step text
keeps the numbering and timers of the source. Source recipe data still drives
matching, allocation and stock calculations. A localized preview uses the
translated description of the recipe quantity and preserves the inventory
units and numerical allocations. Recipe gap shopping entries store the
translated name and the original concept ID when known.

If a translation is missing or its hash differs from the current source,
display uses Chinese with `translation: null` for Japanese or English
requests. Chinese responses retain their original JSON shape. Stale rows stay
in the database. Search and Explore linking only use current translations.
Fork and copy save the translated fields when available and retain the original
Chinese Markdown. Export keeps the existing permissions and serializes stored
recipe fields independently of the display language.

## Prepare translations

Preview work without contacting a provider:

```sh
python -m scripts.translate_howtocook --source ~/StockManagerLocal/HowToCook \
  --locale ja --locale en --dry-run
```

Use repeated `--only dishes/.../recipe.md` to select specific files,
`--limit N` to cap source recipes, or `--out DIRECTORY` to write a staging copy.
The dry-run reports source recipes, language jobs, unmatched units, and a
rough two-characters-per-token estimate. The input estimate includes the
prompt and JSON. The output estimate uses the source text as a proxy.

Outside this phase, running without `--dry-run` uses the configured JSON AI
client. Each recipe-language job uses the ingredient lexicon, including
form-specific names. The generator translates units and quantities using
`stock_manager/data/recipe_units.json`, retries invalid AI output once, and
skips unchanged hashes unless `--force` is provided.

## Publish after deployment or import

1. Apply migration `0030` with `alembic upgrade head`.
2. Import HowToCook with the existing import command. Reimport any original
   recipe whose stored Markdown and current source hash differ. The importer
   records the latest Markdown and SHA-256.
3. Run `python -m scripts.sync_recipe_translations --dry-run` against the target
   database. Inspect the counts for missing and stale sources.
4. Run `python -m scripts.sync_recipe_translations` to publish. The command
   uses `DATABASE_URL` or an explicit `--db-url`.

Keep publication separate from import so deployers can review the translation
set and validate alignment before writing any translations. Run sync again
after later imports or translation changes. The same files can be applied
repeatedly.
