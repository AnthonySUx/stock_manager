# Ingredient lexicon

The server matches stock and recipe ingredients across Chinese, Japanese and
English through concept IDs. For example, 鸡蛋, 卵, たまご and `eggs` all
resolve to `egg`. 五花肉, 豚バラ and `pork belly` resolve to concept `pork`
with form `belly`.

## API

`GET /api/ingredients/lexicon` returns the full JSON bundled with the API. It
uses the same bearer authentication as the recipe endpoints. Account sessions
also send `X-Space-Id`. An invalid token returns `401`.

A successful response has a weak `ETag` such as `W/"20261202"`. Send it back
in `If-None-Match` to get an empty `304` while the version is unchanged. In
production, Caddy compresses `application/json` with gzip or zstd when the
client sends `Accept-Encoding`. The local FastAPI server returns plain JSON.

These responses carry ingredient metadata. Other fields keep their meaning.

| Endpoint | Fields |
| --- | --- |
| `GET /api/recipes` | `ingredients[].concept_id`, `ingredients[].form_id` |
| `GET /api/recipes/{id}` | `ingredients[].concept_id`, `ingredients[].form_id` |
| `GET /api/recipes/recommendations` | `recommendations[].ingredients[]`, each with the ingredient fields and both IDs |

`concept_id` is `null` when the name was not resolved. `form_id` is `null`
when the concept is known but the form is not. Create and update responses
that use the recipe detail shape carry both fields too. Request bodies, recipe
archives and the audit log keep their original shape.

## Data and matching rules

- `concepts[].id` is a stable English snake_case ID. `kind` separates
  ingredients from seasonings. A recipe's own `is_seasoning` flag can refine it.
- `names` holds the preferred name and aliases for `zh-CN`, `ja` and `en`.
  `forms` adds form IDs with their full matchable names in each language.
  Optional `spec_names` are recognized only in stock specifications for
  an already identified concept.
- Names in `no_substring`, and any one-character alias, match only exactly.
  `unresolved` lists inputs that must never be guessed, such as equipment
  names parsed from recipe text.
- `substitutes` and `form_fit` are directional rules with a `fit` level and a
  note in each language. They are part of the API response, and the server
  scores recommendations by concept. A substitute can specify `want_form`
  and `have_form` from the respective concepts. A rule matching both forms
  takes precedence, followed by the requested form, the available form and
  finally a rule without form constraints.
- `recipe_aliases` apply to one HowToCook source path and override the global
  meaning for that recipe. `legacy_ios_aliases` keep the old iOS groups and
  forms. `legacy_server_aliases` keep the old server's literal names for older
  callers.
- Normalization applies Unicode NFKC, case folding, removal of spaces and
  bracketed notes, hiragana–katakana folding, and simple English
  singular/plural handling of the last word. Recipe-specific aliases are
  always checked first.
- Each language has its own exact index, chosen by the script of the name:
  names with kana use Japanese, Latin-only names use English, and other CJK
  names follow the household language. Latin aliases must therefore be listed
  under `en`, and a test checks this.
- English matches only exactly. On a miss, the words in
  `affixes.en_modifiers` (such as `fresh` or `boneless`) are removed and the
  name is looked up exactly once more. There is no substring matching, so
  `juice` never matches `ice`.
- Japanese matches exactly first. Then prefixes and suffixes in
  `affixes.ja_prefixes` and `ja_suffixes` (such as 冷凍, 減塩, 切り落とし,
  缶) are removed and the rest is looked up exactly. If the rest has no kana,
  the Chinese index is checked too. There is no substring matching.
- CJK names are looked up in the order of the household language
  (`default_locale`): Japanese households check Japanese first, others check
  Chinese first. Spellings with different meanings in Chinese and Japanese
  are listed in `Lexicon.ambiguous`, such as 人参, 酒, 米粉 and 柚子. After
  that, Chinese alias substrings of at least two characters are tried,
  longest first. A substring followed by a character in
  `affixes.zh_derived_suffixes` (such as 汁, 奶 or 酱) names a different
  product and is skipped, so 苹果汁 does not resolve to apple.
- Recommendations prefer the concept IDs stored on recipe ingredients.
  Recipes that were not backfilled are resolved on the fly. When neither side
  has a concept, names are compared literally. Unit and quantity checks
  against stock are unchanged.

To maintain the lexicon, edit `stock_manager/data/ingredient_lexicon.json`.
Add the preferred name and common variants in all three languages, and
restrict ambiguous aliases to exact matches. Alias conflicts are checked only
within one language, so a spelling that means different things in Chinese and
Japanese goes under each language separately. When two concepts must share an
alias, set its owner in `alias_priority`. Then raise the integer `version`
and regenerate the shared fixtures with `python -m scripts.export_lexicon_cases`
and `python -m scripts.sync_ios_data`. The server checks for duplicate IDs, alias conflicts and invalid rule references at startup.

## Migration and backfill

Run `alembic upgrade head` as usual. Revision `0029` adds nullable
`concept_id`, `form_id` and `lexicon_version` columns and indexes
`concept_id`. It changes only the schema.

Then fill in existing rows from an environment with the right `DATABASE_URL`,
or pass `--db-url`. The dry run shows the row count, the number of matches and
up to 20 unmatched names.

```sh
python -m scripts.backfill_ingredient_concepts --dry-run
python -m scripts.backfill_ingredient_concepts
```

The script updates ingredient rows with no concept ID, no lexicon version, or
an older version. It commits in batches by primary key and can be run again.
Rows that still do not resolve keep a null ID.
