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


class _Schema(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)


class Names(_Schema):
    name: Word
    aliases: list[Word]


class Form(_Schema):
    id: Id
    names: dict[Locale, list[Word]]


class Concept(_Schema):
    id: Id
    kind: Literal["ingredient", "seasoning"]
    names: dict[Locale, Names]
    forms: list[Form] = Field(default_factory=list)
    no_substring: list[Word] = Field(default_factory=list)


class Substitute(_Schema):
    want: Id
    have: Id
    fit: Fit
    note: dict[Locale, Word]


class FormFit(Substitute):
    concept: Id


class LegacyAlias(_Schema):
    # Kept for clients migrating iOS's old (broader) Chinese groups.
    name: Word
    concept: Id
    form: Id | None = None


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


class Match(NamedTuple):
    concept_id: str
    form_id: str | None = None


class Lexicon:
    def __init__(self, document: Document) -> None:
        self.document = document
        self.version = document.version
        self.concepts: dict[str, Concept] = {}
        candidates: dict[str, set[Match]] = {}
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
            for names in concept.names.values():
                for label in (names.name, *names.aliases):
                    self._add_alias(candidates, labels, label, Match(concept.id))
            for form in concept.forms:
                self._check_languages(form.names, f"{concept.id}/{form.id}")
                for names in form.names.values():
                    for label in names:
                        self._add_alias(candidates, labels, label, Match(concept.id, form.id))
            for label in concept.no_substring:
                key = normalize(label)
                if key not in labels:
                    raise ValueError(f"no_substring {label!r} is not an alias of {concept.id!r}")
                excluded.add(key)
        self._exact = {}
        self._lookup = lru_cache(maxsize=8192)(self._resolve_key)
        used_priorities = set()
        for key, values in candidates.items():
            ids = {value.concept_id for value in values}
            if len(ids) > 1:
                priority = priorities.get(key)
                if priority not in ids:
                    raise ValueError(f"alias conflict {key!r} between {sorted(ids)}")
                values = {value for value in values if value.concept_id == priority}
                used_priorities.add(key)
            explicit = [value for value in values if value.form_id]
            if len(explicit) > 1:
                raise ValueError(f"alias {key!r} points to multiple forms")
            self._exact[key] = explicit[0] if explicit else next(iter(values))
        if priorities.keys() - used_priorities:
            raise ValueError(f"unused alias priority: {sorted(priorities.keys() - used_priorities)}")
        self._unresolved = {normalize(name) for name in document.unresolved}
        if self._unresolved & self._exact.keys():
            raise ValueError("unresolved entries cannot also be aliases")
        self._substrings = sorted(
            (key for key in self._exact if len(key) >= 2 and key not in excluded),
            key=lambda key: (-len(key), key),
        )
        for rule in document.substitutes:
            self._check_languages(rule.note, "substitute")
            if rule.want == rule.have or {rule.want, rule.have} - self.concepts.keys():
                raise ValueError(f"invalid substitute {rule.want!r} -> {rule.have!r}")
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

    def _resolve_key(self, key: str) -> Match | None:
        if key in self._unresolved:
            return None
        if key in self._exact:
            return self._exact[key]
        return next((self._exact[alias] for alias in self._substrings if alias in key), None)

    def resolve(self, name: str, *, recipe_path: str | None = None) -> Match | None:
        key = normalize(name)
        contextual = self._recipe_aliases.get(recipe_path or "", {}).get(key)
        return contextual or self._lookup(key)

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


def resolve(name: str) -> Match | None:
    return get_lexicon().resolve(name)


def ingredient_fields(name: str, *, recipe_path: str | None = None) -> dict:
    lexicon = get_lexicon()
    match = lexicon.resolve(name, recipe_path=recipe_path)
    return {
        "concept_id": match.concept_id if match else None,
        "form_id": match.form_id if match else None,
        "lexicon_version": lexicon.version,
    }


def ingredient_match(row, *, recipe_path: str | None = None) -> Match | None:
    if row.concept_id:
        return Match(row.concept_id, row.form_id)
    return get_lexicon().resolve(row.ingredient_name, recipe_path=recipe_path)
