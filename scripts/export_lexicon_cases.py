"""Export deterministic cross-language fixtures from the server parser."""

import json
from hashlib import sha256

from scripts.sync_ios_data import ROOT
from stock_manager.api.ingredient_lexicon import Match, load

SOURCE = ROOT / "stock_manager/data/ingredient_lexicon.json"
DESTINATION = ROOT / "tests/fixtures/lexicon_cases.json"


def fixture_text() -> str:
    data = SOURCE.read_bytes()
    lexicon = load(data)
    document = lexicon.document
    inputs = dict.fromkeys((alias.name, "zh-CN", None) for alias in document.legacy_ios_aliases)
    for locale in ("zh-CN", "ja", "en"):
        for concept in document.concepts[::9]:
            names = concept.names[locale]
            label = next(iter(names.aliases), names.name)
            inputs[(label, locale, None)] = None
        for name in (
            "人参", "酒", "米粉", "柚子", "苹果汁", "juice", "苹果", "eggs",
            "大葱", "白ねぎ", "ＦＲＥＳＨ　ＥＧＧＳ【Ｌ】", "フレッシュトマト",
            "fresh organic hard-boiled eggs", "boneless skinless chicken breast",
            "organic potatoes", "strawberries", "牛肉丸", "🍎", "",
            "豚肉切り落とし", "冷凍うどん", "減塩醤油", "おろし生姜",
            "チューブにんにく", "さば缶", "野生红蘑菇", "有机 新鲜 鸡蛋（大）",
            "新鲜　猪肉【切丝】", "新鲜（去皮（净重））苹果", "冻 魔芋",
        ):
            inputs[(name, locale, None)] = None
    for name in document.unresolved:
        inputs[(name, "zh-CN", None)] = None
    for name in document.alias_priority:
        for locale in ("zh-CN", "ja", "en"):
            inputs[(name, locale, None)] = None
    for path, aliases in document.recipe_aliases.items():
        for name in aliases:
            inputs[(name, "zh-CN", path)] = None

    resolutions = []
    for name, locale, path in inputs:
        match = lexicon.resolve(name, locale=locale, recipe_path=path)
        resolutions.append(dict(
            name=name, locale=locale, recipe_path=path,
            expected=match._asdict() if match else None,
        ))

    substitutions = []
    pairs = sorted({(rule.want, rule.have) for rule in document.substitutes})
    for want, have in pairs:
        want_forms = [None, *(form.id for form in lexicon.concepts[want].forms)]
        have_forms = [None, *(form.id for form in lexicon.concepts[have].forms)]
        for want_form in want_forms:
            for have_form in have_forms:
                rule = lexicon.substitute(Match(want, want_form), Match(have, have_form))
                substitutions.append(dict(
                    want=want, have=have, want_form=want_form, have_form=have_form,
                    expected=dict(fit=rule.fit, note=rule.note) if rule else None,
                ))
    fixture = dict(
        lexicon_sha256=sha256(data).hexdigest(),
        version=lexicon.version,
        resolutions=resolutions,
        substitutions=substitutions,
    )
    return json.dumps(fixture, ensure_ascii=False, indent=2) + "\n"


def main() -> None:
    DESTINATION.parent.mkdir(parents=True, exist_ok=True)
    DESTINATION.write_text(fixture_text(), encoding="utf-8")


if __name__ == "__main__":
    main()
