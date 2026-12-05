"""Versioned, multilingual ingredient identity. No database access at import time."""

from __future__ import annotations

import re
import unicodedata
from functools import lru_cache
from importlib.resources import files
from typing import Annotated, Literal, NamedTuple

from pydantic import BaseModel, ConfigDict, Field

Locale = Literal["zh-CN", "ja", "en"]
Fit = Literal["exact", "good", "ok", "poor"]
Id = Annotated[str, Field(pattern=r"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$", max_length=64)]
Word = Annotated[str, Field(min_length=1)]
_LOCALES = {"zh-CN", "ja", "en"}
_BRACKETS = re.compile(r"\([^()]*\)|【[^【】]*】")
_PREFIX = re.compile(
    r"^(?:新鲜|有机|冷冻|冰鲜|进口|散装|精品|带皮|国産|冷凍|有機|輸入|生鮮|"
    r"(?:fresh|organic|frozen|imported)\b[\s-]*)"
)
_PLURALS = {
    "tomatoes": "tomato", "potatoes": "potato", "leaves": "leaf",
    "knives": "knife", "olives": "olive",
}


def normalize(name: str) -> str:
    """Normalize spelling without guessing culinary equivalence."""
    text = unicodedata.normalize("NFKC", name).casefold().strip()
    while (clean := _BRACKETS.sub("", text)) != text:
        text = clean
    text = text.strip()
    while (prefix := _PREFIX.match(text)) and text[prefix.end():].strip():
        text = text[prefix.end():].strip()
    text = "".join(
        chr(ord(char) - 0x60) if "ァ" <= char <= "ヶ" else char
        for char in text
    )

    def singular(match: re.Match) -> str:
        word = match[0]
        if word in _PLURALS:
            return _PLURALS[word]
        if len(word) > 4 and word.endswith("ies"):
            return word[:-3] + "y"
        if len(word) > 4 and word.endswith(("ches", "shes", "xes", "sses", "zzes")):
            return word[:-2]
        if len(word) > 3 and word.endswith("s") and not word.endswith(("ss", "us", "is", "ous")):
            return word[:-1]
        return word

    return "".join(re.sub(r"[a-z]+$", singular, text.rstrip()).split())


_KANA = re.compile(r"[぀-ゟ゠-ヿㇰ-ㇿ]")
_WORD_SPLIT = re.compile(r"[\s\-_,/&+]+")


def _strip_brackets(text: str) -> str:
    while (clean := _BRACKETS.sub("", text)) != text:
        text = clean
    return text


def script_of(name: str) -> Literal["ja", "en", "han"]:
    """Which spelling rules apply: kana means Japanese, plain ASCII means English."""
    text = _strip_brackets(unicodedata.normalize("NFKC", name))
    if _KANA.search(text):
        return "ja"
    if text.isascii() and any(char.isalpha() for char in text):
        return "en"
    return "han"


class _Schema(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Names(_Schema):
    name: Word
    aliases: list[Word]


class Form(_Schema):
    id: Id
    names: dict[Locale, list[Word]]
    spec_names: dict[Locale, list[Word]] = Field(default_factory=dict)


class Concept(_Schema):
    id: Id
    kind: Literal["ingredient", "seasoning"]
    names: dict[Locale, Names]
    forms: list[Form] = Field(default_factory=list)
    no_substring: list[Word] = Field(default_factory=list)


class _FitRule(_Schema):
    want: Id
    have: Id
    fit: Fit
    note: dict[Locale, Word]


class Substitute(_FitRule):
    want_form: Id | None = None
    have_form: Id | None = None


class FormFit(_FitRule):
    concept: Id


class LegacyAlias(_Schema):
    # Kept for clients migrating iOS's old (broader) Chinese groups.
    name: Word
    concept: Id
    form: Id | None = None


class Affixes(_Schema):
    """Spelling rules applied only after an exact lookup fails."""

    # Japanese: stripped from either end, then the remainder is looked up exactly.
    ja_prefixes: list[Word] = Field(default_factory=list)
    ja_suffixes: list[Word] = Field(default_factory=list)
    # English: whole words dropped before a second exact lookup ("hard boiled eggs" -> "eggs").
    en_modifiers: list[Word] = Field(default_factory=list)
    # Chinese: a substring match is rejected when one of these follows it,
    # because the name is then a product made from the ingredient (苹果汁, 杏仁奶).
    zh_derived_suffixes: list[Word] = Field(default_factory=list)


class Document(_Schema):
    version: Annotated[int, Field(gt=0)]
    concepts: Annotated[list[Concept], Field(min_length=1)]
    substitutes: list[Substitute]
    form_fit: list[FormFit]
    legacy_ios_aliases: list[LegacyAlias] = Field(default_factory=list)
    legacy_server_aliases: dict[Word, list[Word]] = Field(default_factory=dict)
    recipe_aliases: dict[str, dict[str, Word]] = Field(default_factory=dict)
    unresolved: list[Word] = Field(default_factory=list)
    alias_priority: dict[str, Id] = Field(default_factory=dict)
    affixes: Affixes = Field(default_factory=Affixes)


class Match(NamedTuple):
    concept_id: str
    form_id: str | None = None


class Lexicon:
    def __init__(self, document: Document) -> None:
        self.document = document
        self.version = document.version
        self.concepts: dict[str, Concept] = {}
        # Each language has its own exact index: the same spelling may mean
        # different things (人参 is ginseng in Chinese and carrot in Japanese).
        candidates: dict[str, dict[str, set[Match]]] = {locale: {} for locale in _LOCALES}
        excluded: set[str] = set()
        forms: dict[str, set[str]] = {}
        priorities = {normalize(alias): concept for alias, concept in document.alias_priority.items()}
        for concept in document.concepts:
            if concept.id in self.concepts:
                raise ValueError(f"duplicate concept id {concept.id!r}")
            self.concepts[concept.id] = concept
            self._check_languages(concept.names, concept.id)
            forms[concept.id] = {form.id for form in concept.forms}
            if len(forms[concept.id]) != len(concept.forms):
                raise ValueError(f"duplicate form id in {concept.id!r}")
            labels = set()
            for locale, names in concept.names.items():
                for label in (names.name, *names.aliases):
                    self._add_alias(candidates[locale], labels, label, Match(concept.id))
            for form in concept.forms:
                self._check_languages(form.names, f"{concept.id}/{form.id}")
                for locale, names in form.names.items():
                    for label in names:
                        self._add_alias(candidates[locale], labels, label, Match(concept.id, form.id))
            for label in concept.no_substring:
                key = normalize(label)
                if key not in labels:
                    raise ValueError(f"no_substring {label!r} is not an alias of {concept.id!r}")
                excluded.add(key)
        used_priorities = set()
        self._by_locale: dict[str, dict[str, Match]] = {}
        for locale, table in candidates.items():
            index = {}
            for key, values in table.items():
                ids = {value.concept_id for value in values}
                if len(ids) > 1:
                    priority = priorities.get(key)
                    if priority not in ids:
                        raise ValueError(f"alias conflict {key!r} between {sorted(ids)} in {locale}")
                    values = {value for value in values if value.concept_id == priority}
                    used_priorities.add(key)
                explicit = [value for value in values if value.form_id]
                if len(explicit) > 1:
                    raise ValueError(f"alias {key!r} points to multiple forms")
                index[key] = explicit[0] if explicit else next(iter(values))
            self._by_locale[locale] = index
        if priorities.keys() - used_priorities:
            raise ValueError(f"unused alias priority: {sorted(priorities.keys() - used_priorities)}")
        # Language-free view for callers that cannot tell the language:
        # Chinese wins, then Japanese, then English.
        self._exact: dict[str, Match] = {}
        for locale in ("en", "ja", "zh-CN"):
            self._exact.update(self._by_locale[locale])
        self.ambiguous: dict[str, dict[str, str]] = {}
        for key in self._exact:
            meanings = {
                locale: index[key].concept_id for locale, index in self._by_locale.items() if key in index
            }
            if len(set(meanings.values())) > 1:
                self.ambiguous[key] = meanings
        self._unresolved = {normalize(name) for name in document.unresolved}
        if self._unresolved & self._exact.keys():
            raise ValueError("unresolved entries cannot also be aliases")
        # Only Chinese takes part in substring matching: Chinese names put the
        # ingredient last (猪肉丝, 嫩豆腐). In English and Japanese, substrings
        # mislead (juice -> ice, sweet potato -> potato, アイスクリーム -> cream).
        self._substrings = sorted(
            (key for key in self._by_locale["zh-CN"] if len(key) >= 2 and key not in excluded),
            key=lambda key: (-len(key), key),
        )
        affixes = document.affixes
        self._ja_prefixes = ("", *sorted({normalize(word) for word in affixes.ja_prefixes}, key=len, reverse=True))
        self._ja_suffixes = ("", *sorted({normalize(word) for word in affixes.ja_suffixes}, key=len, reverse=True))
        self._en_modifiers = {word.casefold() for word in affixes.en_modifiers}
        self._zh_derived = tuple(sorted({normalize(word) for word in affixes.zh_derived_suffixes}, key=len, reverse=True))
        self._substitutes: dict[tuple[str, str, str | None, str | None], Substitute] = {}
        for rule in document.substitutes:
            self._check_languages(rule.note, "substitute")
            if rule.want == rule.have or {rule.want, rule.have} - self.concepts.keys():
                raise ValueError(f"invalid substitute {rule.want!r} -> {rule.have!r}")
            for concept, form in ((rule.want, rule.want_form), (rule.have, rule.have_form)):
                if form is not None and form not in forms[concept]:
                    raise ValueError(f"unknown substitute form {concept!r}/{form!r}")
            key = (rule.want, rule.have, rule.want_form, rule.have_form)
            if key in self._substitutes:
                raise ValueError(f"duplicate substitute {key!r}")
            self._substitutes[key] = rule
        for rule in document.form_fit:
            self._check_languages(rule.note, "form fit")
            if {rule.want, rule.have} - forms.get(rule.concept, set()):
                raise ValueError(f"unknown form in form fit {rule.concept!r}")
        for alias in document.legacy_ios_aliases:
            if alias.concept not in forms or (alias.form and alias.form not in forms[alias.concept]):
                raise ValueError(f"unknown concept or form in legacy iOS alias {alias.name!r}")
        self._recipe_aliases = {}
        for path, aliases in document.recipe_aliases.items():
            lookup = {}
            for alias, target in aliases.items():
                found = self._exact.get(normalize(target))
                if found is None:
                    raise ValueError(f"unknown recipe alias target {target!r} in {path!r}")
                lookup[normalize(alias)] = found
            self._recipe_aliases[path] = lookup
        self._lookup = lru_cache(maxsize=8192)(self._resolve_uncached)

    @staticmethod
    def _check_languages(mapping: dict, where: str) -> None:
        if mapping.keys() != _LOCALES:
            raise ValueError(f"{where!r} must provide zh-CN, ja and en")

    @staticmethod
    def _add_alias(candidates: dict[str, set[Match]], labels: set[str], label: str, match: Match) -> None:
        key = normalize(label)
        if not key:
            raise ValueError(f"empty normalized alias {label!r} in {match.concept_id!r}")
        candidates.setdefault(key, set()).add(match)
        labels.add(key)

    def _resolve_uncached(self, name: str, locale: str | None) -> Match | None:
        key = normalize(name)
        if not key or key in self._unresolved:
            return None
        script = script_of(name)
        if script == "en":
            return self._resolve_english(name, key)
        if script == "ja":
            return self._resolve_japanese(key)
        return self._resolve_han(key, locale)

    def _resolve_english(self, name: str, key: str) -> Match | None:
        index = self._by_locale["en"]
        if key in index:
            return index[key]
        words = [word for word in _WORD_SPLIT.split(_strip_brackets(unicodedata.normalize("NFKC", name).casefold())) if word]
        kept = [word for word in words if word not in self._en_modifiers]
        if kept and len(kept) < len(words):
            reduced = normalize(" ".join(kept))
            if reduced not in self._unresolved:
                return index.get(reduced)
        return None

    def _resolve_japanese(self, key: str) -> Match | None:
        index, chinese = self._by_locale["ja"], self._by_locale["zh-CN"]
        if key in index:
            return index[key]
        rests = set()
        for prefix in self._ja_prefixes:
            if not key.startswith(prefix):
                continue
            head = key[len(prefix):]
            for suffix in self._ja_suffixes:
                if suffix and not head.endswith(suffix):
                    continue
                rest = head[:len(head) - len(suffix)] if suffix else head
                if rest and rest != key and rest not in self._unresolved:
                    rests.add(rest)
        # Prefer the spelling that strips the least.
        for rest in sorted(rests, key=lambda text: (-len(text), text)):
            match = index.get(rest) or (chinese.get(rest) if not _KANA.search(rest) else None)
            if match:
                return match
        return None

    def _resolve_han(self, key: str, locale: str | None) -> Match | None:
        order = ("ja", "zh-CN") if locale == "ja" else ("zh-CN", "ja")
        for language in order:
            match = self._by_locale[language].get(key)
            if match:
                return match
        chinese = self._by_locale["zh-CN"]
        for alias in self._substrings:
            at = key.rfind(alias)
            if at < 0:
                continue
            if key[at + len(alias):].startswith(self._zh_derived):
                continue
            return chinese[alias]
        # Kanji-only Japanese names can still carry a Japanese prefix (減塩醤油).
        return self._resolve_japanese(key)

    def resolve(
        self, name: str, *, recipe_path: str | None = None, locale: str | None = None,
    ) -> Match | None:
        """Resolve a name to a concept.

        `locale` is the language the name was written in, when known. It only
        matters for kanji-only names that mean different things in Chinese and
        Japanese; kana and ASCII names identify their own language.
        """
        contextual = self._recipe_aliases.get(recipe_path or "", {}).get(normalize(name))
        return contextual or self._lookup(name, locale if locale in _LOCALES else None)

    def substitute(self, want: Match, have: Match) -> Substitute | None:
        """Prefer two form constraints, then the wanted form, then the stocked form."""
        for want_form, have_form in (
            (want.form_id, have.form_id), (want.form_id, None), (None, have.form_id), (None, None),
        ):
            rule = self._substitutes.get((want.concept_id, have.concept_id, want_form, have_form))
            if rule is not None:
                return rule
        return None

    def synonym_map(self) -> dict[str, list[str]]:
        """Exact spellings for legacy title and duplicate matching."""
        result = {}
        for concept in self.concepts.values():
            primary = concept.names["zh-CN"].name
            aliases = dict.fromkeys(
                label for names in concept.names.values() for label in (names.name, *names.aliases)
            )
            aliases.update(dict.fromkeys(
                label for form in concept.forms for names in form.names.values() for label in names
            ))
            aliases.pop(primary, None)
            result[primary] = [alias for alias in aliases if self._exact[normalize(alias)].concept_id == concept.id]
        return result


def load(data: str | bytes) -> Lexicon:
    """Parse and validate a complete versioned lexicon."""
    return Lexicon(Document.model_validate_json(data))


@lru_cache(maxsize=1)
def get_lexicon() -> Lexicon:
    file = files("stock_manager").joinpath("data", "ingredient_lexicon.json")
    try:
        return load(file.read_bytes())
    except (ValueError, OSError) as exc:
        raise RuntimeError(f"Invalid ingredient lexicon {file}: {exc}") from exc


def resolve(name: str, *, locale: str | None = None) -> Match | None:
    return get_lexicon().resolve(name, locale=locale)


def ingredient_fields(name: str, *, recipe_path: str | None = None, locale: str | None = None) -> dict:
    lexicon = get_lexicon()
    match = lexicon.resolve(name, recipe_path=recipe_path, locale=locale)
    return {
        "concept_id": match.concept_id if match else None,
        "form_id": match.form_id if match else None,
        "lexicon_version": lexicon.version,
    }


def ingredient_match(row, *, recipe_path: str | None = None, locale: str | None = None) -> Match | None:
    if row.concept_id:
        return Match(row.concept_id, row.form_id)
    return get_lexicon().resolve(row.ingredient_name, recipe_path=recipe_path, locale=locale)
