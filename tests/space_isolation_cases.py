"""Route-level isolation contracts. Test dispatch is in test_space_isolation.py."""

from dataclasses import dataclass, field


@dataclass(frozen=True)
class Case:
    kind: str
    body: dict | None = None
    query: dict = field(default_factory=dict)
    upload: str | None = None
    reason: str = ""


RESOURCE = {
    ("GET", "/api/items/{item_id}"): Case("resource"),
    ("POST", "/api/items"): Case("resource", upload="item"),
    ("PATCH", "/api/items/{item_id}"): Case("resource", {"name": "Foreign change"}),
    ("POST", "/api/items/{item_id}/move"): Case("resource", {"target_space_id": "$target_space_id", "location": "Counter"}),
    ("POST", "/api/items/{item_id}/consume"): Case("resource", {"quantity": 1}),
    ("DELETE", "/api/items/{item_id}"): Case("resource"),
    ("GET", "/api/categories/{category_id}"): Case("resource"),
    ("POST", "/api/categories"): Case("resource", {"name": "Foreign category", "parent_id": "$category_id"}),
    ("PATCH", "/api/categories/{category_id}"): Case("resource", {"name": "Foreign change"}),
    ("DELETE", "/api/categories/{category_id}"): Case("resource"),
    ("PATCH", "/api/members/{member_id}"): Case("resource", {"name": "Foreign change"}),
    ("POST", "/api/members/{member_id}/archive"): Case("resource"),
    ("PUT", "/api/members/{member_id}/pin"): Case("resource", {"pin": "1234"}),
    ("DELETE", "/api/members/{member_id}/pin"): Case("resource", {"force": True}),
    ("POST", "/api/members/{member_id}/verify-pin"): Case("resource", {"pin": "1234"}),
    ("GET", "/api/restock/{item_id}"): Case("resource"),
    ("POST", "/api/restock"): Case("resource", {"name": "Foreign restock", "category_id": "$category_id"}),
    ("PATCH", "/api/restock/{item_id}"): Case("resource", {"name": "Foreign change"}),
    ("POST", "/api/restock/{item_id}/needed-now"): Case("resource"),
    ("POST", "/api/restock/{item_id}/not-needed-now"): Case("resource"),
    ("GET", "/api/restock/{item_id}/stock-draft"): Case("resource"),
    ("POST", "/api/restock/{item_id}/done"): Case("resource", {"purchased_quantity": 1, "location": "Counter"}),
    ("POST", "/api/restock/{item_id}/shopping-check"): Case("resource"),
    ("POST", "/api/restock/{item_id}/shopping-uncheck"): Case("resource"),
    ("DELETE", "/api/restock/{item_id}"): Case("resource"),
    ("GET", "/api/restock/{item_id}/photos"): Case("resource"),
    ("POST", "/api/restock/{item_id}/photos"): Case("resource", upload="photo"),
    ("PATCH", "/api/note-photos/{photo_id}"): Case("resource", {"position": 2}),
    ("DELETE", "/api/note-photos/{photo_id}"): Case("resource"),
    ("GET", "/api/note-photos/{photo_id}/image"): Case("resource"),
    ("GET", "/api/meals/{meal_id}"): Case("resource"),
    ("POST", "/api/meals"): Case("resource", {"date": "2026-11-30", "slot": "dinner", "entries": [{"recipe_id": "$recipe_id"}]}),
    ("PATCH", "/api/meals/{meal_id}"): Case("resource", {"note": "Foreign change"}),
    ("DELETE", "/api/meals/{meal_id}"): Case("resource"),
    ("POST", "/api/meals/{meal_id}/entries"): Case("resource", {"text": "Foreign change"}),
    ("DELETE", "/api/meals/{meal_id}/entries/{entry_id}"): Case("resource"),
    ("PUT", "/api/meals/{meal_id}/entries/order"): Case("resource", {"entry_ids": ["$entry_id"]}),
    ("POST", "/api/meals/{meal_id}/copy"): Case("resource", {"target_space_id": "$target_space_id"}),
    ("POST", "/api/meals/{meal_id}/status"): Case("resource", {"status": "done"}),
    ("PUT", "/api/meals/{meal_id}/entries/{entry_id}/vote"): Case("resource", {"value": "want"}),
    ("DELETE", "/api/meals/{meal_id}/entries/{entry_id}/vote"): Case("resource"),
    ("POST", "/api/wishes"): Case("resource", {"recipe_id": "$recipe_id"}),
    ("POST", "/api/wishes/{wish_id}/plan"): Case("resource", {"date": "2026-11-30", "slot": "dinner"}),
    ("POST", "/api/wishes/{wish_id}/dismiss"): Case("resource"),
    ("PUT", "/api/wishes/{wish_id}/vote"): Case("resource", {"value": "want"}),
    ("DELETE", "/api/wishes/{wish_id}/vote"): Case("resource"),
    ("POST", "/api/recipes/explore"): Case("resource", {"mode": "structured", "structured": {"inventory_item_ids": ["$item_id"]}}),
    ("POST", "/api/recipes/explore/stream"): Case("resource", {"mode": "structured", "structured": {"inventory_item_ids": ["$item_id"]}}),
    ("POST", "/api/recipes/cook-preview"): Case("resource", {"recipe_ids": ["$recipe_id"]}),
    ("GET", "/api/recipes/{recipe_id}/consume-preview"): Case("resource"),
    ("POST", "/api/recipes/{recipe_id}/missing-to-restock"): Case("resource"),
    ("POST", "/api/recipes/{recipe_id}/cook"): Case("resource", {}),
    ("GET", "/api/recipes/export"): Case("resource", query={"ids": "$recipe_id"}),
    ("GET", "/api/recipes/{recipe_id}"): Case("resource"),
    ("PATCH", "/api/recipes/{recipe_id}"): Case("resource", {"title": "Foreign change"}),
    ("DELETE", "/api/recipes/{recipe_id}"): Case("resource"),
    ("POST", "/api/recipes/{recipe_id}/copy"): Case("resource", {"target_space_id": "$target_space_id"}),
    ("POST", "/api/recipes/{recipe_id}/fork"): Case("resource"),
    ("POST", "/api/recipes/{recipe_id}/favorite"): Case("resource"),
    ("DELETE", "/api/recipes/{recipe_id}/favorite"): Case("resource"),
    ("GET", "/api/recipes/{recipe_id}/photos"): Case("resource"),
    ("POST", "/api/recipes/{recipe_id}/photos"): Case("resource", upload="photo"),
    ("PATCH", "/api/recipes/{recipe_id}/photos/{photo_id}"): Case("resource", {"position": 2}),
    ("DELETE", "/api/recipes/{recipe_id}/photos/{photo_id}"): Case("resource"),
    ("PUT", "/api/recipes/{recipe_id}/cover"): Case("resource", {"photo_id": "$photo_id"}),
    ("DELETE", "/api/recipes/{recipe_id}/cover"): Case("resource"),
    ("GET", "/api/photos/{photo_id}/image"): Case("resource"),
    ("GET", "/api/recipes/{recipe_id}/cook-history"): Case("resource"),
    ("POST", "/api/intake/confirm"): Case("resource", upload="intake"),
    ("POST", "/api/dining-notes"): Case("resource", {"title": "Foreign dinner", "eaten_on": "2026-11-30", "recipe_id": "$recipe_id"}),
    ("GET", "/api/dining-notes/{note_id}"): Case("resource"),
    ("PATCH", "/api/dining-notes/{note_id}"): Case("resource", {"title": "Foreign change"}),
    ("DELETE", "/api/dining-notes/{note_id}"): Case("resource"),
    ("POST", "/api/dining-notes/{note_id}/photos"): Case("resource", upload="photo"),
    ("GET", "/api/dining-notes/{note_id}/photos/{photo_id}/image"): Case("resource"),
    ("DELETE", "/api/dining-notes/{note_id}/photos/{photo_id}"): Case("resource"),
    ("POST", "/api/dining-notes/{note_id}/guess-recipe"): Case("resource", {}),
    ("GET", "/api/ai-jobs/{job_id}"): Case("resource"),
    ("GET", "/api/ai-jobs/{job_id}/result-download"): Case("resource"),
    ("DELETE", "/api/ai-jobs/{job_id}"): Case("resource"),
}

LIST = {
    ("GET", "/api/items"): Case("list"),
    ("GET", "/api/items/search"): Case("list", query={"keyword": "Sentinel"}),
    ("GET", "/api/items/reminders"): Case("list"),
    ("GET", "/api/restock"): Case("list"),
    ("GET", "/api/restock/duplicates"): Case("list", query={"name": "Sentinel"}),
    ("GET", "/api/categories"): Case("list"),
    ("GET", "/api/categories/flat"): Case("list"),
    ("GET", "/api/members"): Case("list"),
    ("GET", "/api/recipes"): Case("list"),
    ("GET", "/api/recipes/recommendations"): Case("list"),
    ("GET", "/api/meals"): Case("list"),
    ("GET", "/api/wishes"): Case("list"),
    ("GET", "/api/dining-notes"): Case("list"),
    ("GET", "/api/note-photos/products"): Case("list"),
    ("GET", "/api/note-photos/products/{product_key:path}"): Case("list"),
    ("GET", "/api/ai-jobs"): Case("list"),
    ("GET", "/api/activity"): Case("list"),
}

STATE = {
    ("GET", "/api/settings"): Case("state"),
    ("PATCH", "/api/settings"): Case("state"),
    ("GET", "/api/calendar"): Case("state"),
    ("POST", "/api/members"): Case("state"),
    ("POST", "/api/items/clean"): Case("state"),
    ("POST", "/api/restock/clean"): Case("state"),
    ("POST", "/api/recipes"): Case("state"),
    ("POST", "/api/recipes/import"): Case("state"),
    ("POST", "/api/recipes/explore/expand"): Case("state"),
    ("POST", "/api/recipes/parse-text-jobs"): Case("state"),
    ("POST", "/api/intake/parse"): Case("state"),
    ("POST", "/api/intake/parse-jobs"): Case("state"),
}

STATELESS = {
    ("GET", "/api/recipes/sources"): Case("stateless", reason="Static HowToCook attribution. It does not read or write space data."),
    ("GET", "/api/equipment"): Case("stateless", reason="Static server-wide equipment catalog. It does not read or write space data."),
    ("POST", "/api/speech/transcribe"): Case("stateless", reason="Transcribes the uploaded recording with server-wide ASR. It does not read or write space data."),
}

CASES = RESOURCE | LIST | STATE | STATELESS
