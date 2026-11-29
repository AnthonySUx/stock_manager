"""Persistent shopping note photos and shared media files."""

import pytest

from stock_manager.api import media
from tests.helpers import make_item_create_payload, make_restock_create_payload
from tests.test_performance_reads import count_sql
from tests.test_recipe_photos import image_bytes, make_recipe, upload


@pytest.fixture
def note_client(tmp_path, monkeypatch, request):
    monkeypatch.setenv("MEDIA_DIR", str(tmp_path / "note-media"))
    return request.getfixturevalue("client")


def _entry(client, name, **fields):
    category_id = client.get("/api/categories").json()[0]["id"]
    response = client.post("/api/restock", json=make_restock_create_payload(
        name=name, category_id=category_id, **fields,
    ))
    assert response.status_code == 201, response.text
    return response.json()


def _note_url(item):
    return f"/api/restock/{item['id']}/photos"


def _upload(client, item, *, color="red", headers=None):
    return client.post(_note_url(item), files={"file": ("package.png", image_bytes(color=color))}, headers=headers)


def _photo(client, item, *, color="red", headers=None):
    response = _upload(client, item, color=color, headers=headers)
    assert response.status_code == 201, response.text
    return response.json()


def _finish(client, item):
    response = client.post(f"/api/restock/{item['id']}/done", json={
        "purchased_quantity": 12, "location": "Fridge",
    })
    assert response.status_code == 200, response.text


def test_upload_list_reorder_delete_and_limit(note_client):
    client = note_client
    entry = _entry(client, "Green Tea")
    member = client.post("/api/members", json={"name": "Alex", "color": "#123456"}).json()
    first = _photo(client, entry, headers={"X-Member-Id": str(member["id"])})
    second = _photo(client, entry, color="blue")
    third = _photo(client, entry, color="green")
    assert first["created_by_member_id"] == member["id"]
    assert second["created_by_member_id"] is None
    assert first["byte_size"] > 0
    assert client.get(_note_url(entry)).json() == [first, second, third]
    products = client.get("/api/note-photos/products").json()
    assert products == [{"product_key": "greentea", "display_name": "Green Tea", "count": 3}]
    assert client.get("/api/note-photos/products/greentea").json() == [first, second, third]

    limited = _upload(client, entry, color="yellow")
    assert (limited.status_code, limited.json()["code"]) == (422, "photo_limit_reached")
    assert limited.json()["params"] == {"group": "restock_note", "limit": 3}

    path = f"/api/note-photos/{first['id']}"
    moved = client.patch(path, json={"position": 10})
    assert moved.status_code == 200, moved.text
    assert [photo["id"] for photo in client.get(_note_url(entry)).json()] == [
        second["id"], third["id"], first["id"],
    ]
    assert client.delete(path).status_code == 204
    assert client.get(first["image_url"]).status_code == 404
    assert client.get(f"/api/restock/{entry['id']}").json()["note_photo_count"] == 2


def test_names_share_by_case_and_spaces_but_not_by_synonym(note_client):
    client = note_client
    first = _entry(client, "Matcha / Tea")
    first_photo = _photo(client, first)
    variant = _entry(client, "mAtCha/   tEa")
    second_photo = _photo(client, variant, color="green")
    assert second_photo["display_name"] == first_photo["display_name"] == "Matcha / Tea"
    assert client.get(_note_url(variant)).json() == [first_photo, second_photo]
    assert client.get("/api/note-photos/products/matcha%2Ftea").json() == [first_photo, second_photo]

    light = _entry(client, "生抽")
    dark = _entry(client, "老抽")
    _photo(client, light)
    assert client.get(_note_url(dark)).json() == []


def test_photos_survive_done_clean_and_delete(note_client):
    client = note_client
    original = _entry(client, "Milk")
    photo = _photo(client, original)
    _finish(client, original)
    assert client.get(_note_url(original)).json() == [photo]
    done_upload = _upload(client, original)
    assert (done_upload.status_code, done_upload.json()["code"]) == (409, "restock_already_done")
    assert client.post("/api/restock/clean").status_code == 200
    assert client.get(_note_url(original)).status_code == 404

    another = _entry(client, "milk")
    assert client.get(_note_url(another)).json() == [photo]
    assert client.delete(f"/api/restock/{another['id']}").status_code == 200
    latest = _entry(client, "MILK")
    assert client.get(_note_url(latest)).json() == [photo]


def test_source_fallback_and_batch_photo_counts(note_client):
    client = note_client
    category_id = client.get("/api/categories").json()[0]["id"]
    source = client.post("/api/items", json=make_item_create_payload(
        name="Source", category_id=category_id,
    )).json()
    source_entry = _entry(client, "Source")
    from_source = _photo(client, source_entry)
    target = _entry(client, "Target", source_item_id=source["id"])
    own = _photo(client, target, color="green")
    same = _entry(client, "S o u r c e", source_item_id=source["id"])

    assert client.get(_note_url(target)).json() == [own, {**from_source, "via_source_item": True}]
    assert client.get(_note_url(same)).json() == [from_source]
    with count_sql() as statements:
        response = client.get("/api/restock")
    assert response.status_code == 200, response.text
    assert {row["id"]: row["note_photo_count"] for row in response.json()} == {
        source_entry["id"]: 1, target["id"]: 2, same["id"]: 1,
    }
    assert len([s for s in statements if s.startswith("select") and "from product_note_photos" in s]) == 1


def test_shared_files_remain_until_both_reference_tables_release_them(note_client):
    client = note_client
    recipe = make_recipe(client)
    entry = _entry(client, "Package")
    note = _photo(client, entry)
    recipe_photo = upload(client, recipe).json()
    path = f"/api/recipes/{recipe}/photos/{recipe_photo['id']}"

    for size in ("full", "thumb"):
        response = client.get(note["image_url"], params={"size": size})
        recipe_image = client.get(f"/api/photos/{recipe_photo['id']}/image", params={"size": size})
        assert response.status_code == recipe_image.status_code == 200
        for header in ("ETag", "Cache-Control", "Content-Type"):
            assert response.headers[header] == recipe_image.headers[header]
        assert response.content == recipe_image.content
        cached = client.get(note["image_url"], params={"size": size}, headers={
            "If-None-Match": response.headers["ETag"],
        })
        assert cached.status_code == 304

    assert client.delete(path).status_code == 204
    assert client.get(note["image_url"]).status_code == 200
    another_recipe_photo = upload(client, recipe).json()["id"]
    assert client.delete(f"/api/note-photos/{note['id']}").status_code == 204
    assert client.get(f"/api/photos/{another_recipe_photo}/image").status_code == 200
    assert client.delete(f"/api/recipes/{recipe}/photos/{another_recipe_photo}").status_code == 204
    assert not media.image_path(note["sha256"]).exists()
    assert not media.image_path(note["sha256"], "thumb").exists()


def test_disabled_storage_hides_existing_note_counts(note_client, monkeypatch):
    client = note_client
    entry = _entry(client, "Tea")
    photo = _photo(client, entry)
    monkeypatch.delenv("MEDIA_DIR")
    media.reload_config()

    responses = [
        client.get(_note_url(entry)), _upload(client, entry),
        client.get("/api/note-photos/products"), client.get("/api/note-photos/products/tea"),
        client.get(photo["image_url"]), client.patch(f"/api/note-photos/{photo['id']}", json={"position": 2}),
        client.delete(f"/api/note-photos/{photo['id']}"),
    ]
    assert all((r.status_code, r.json()["code"]) == (503, "media_unavailable") for r in responses)
    assert client.get(f"/api/restock/{entry['id']}").json()["note_photo_count"] == 0
    assert client.get("/api/restock").json()[0]["note_photo_count"] == 0


def test_aliases_share_positions_and_capacity_in_sqlite(note_client):
    first = _entry(note_client, "Green Tea")
    second = _entry(note_client, " gREENtea ")
    photos = [_photo(note_client, entry, color=color) for entry, color in (
        (first, "red"), (second, "blue"), (first, "green"),
    )]
    assert [photo["position"] for photo in photos] == [0, 1, 2]
    assert _upload(note_client, second).json()["code"] == "photo_limit_reached"
    assert note_client.delete(f"/api/note-photos/{photos[1]['id']}").status_code == 204
    assert _photo(note_client, second)["position"] == 3
