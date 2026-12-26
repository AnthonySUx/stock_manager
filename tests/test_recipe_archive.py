"""Recipe bundles with isolated media storage and bounded ZIP fixtures."""

import json
import stat
from hashlib import sha256
from io import BytesIO
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

import pytest
from sqlalchemy import func, select

from stock_manager.api import recipe_archive
from stock_manager.api.models import ActivityLog, Recipe, RecipePhoto
from tests.test_recipe_photos import image_bytes

EXPORT = "/api/recipes/export"
IMPORT = "/api/recipes/import"


@pytest.fixture
def archive_client(tmp_path, monkeypatch, request):
    root = tmp_path / "media"
    monkeypatch.setenv("MEDIA_DIR", str(root))
    return request.getfixturevalue("client"), root


def _manifest(*recipes, **fields):
    return {"format": "stock_manager.recipes", "version": 1, "recipes": recipes, **fields}


def _recipe(**fields):
    return {"title": "Soup", "category": "soup", **fields}


def _archive(manifest, files=(), *, manifest_path="recipes.json"):
    output = BytesIO()
    with ZipFile(output, "w", ZIP_DEFLATED) as archive:
        archive.writestr(manifest_path, json.dumps(manifest))
        for name, data in files:
            archive.writestr(name, data)
    return output.getvalue()


def _upload(client, data, **params):
    return client.post(IMPORT, params=params, files={"file": ("recipes.zip", data, "application/zip")})


def _read_manifest(data):
    with ZipFile(BytesIO(data)) as archive:
        return json.loads(archive.read("recipes.json"))


def _photo(data, **fields):
    return {"file": f"photos/{sha256(data).hexdigest()}.jpg", "group": "gallery", "position": 0, **fields}


def _count(db, model):
    return db.scalar(select(func.count()).select_from(model))


def test_export_filters_recipes_and_round_trips_photos_and_cover(archive_client, db_session):
    client, _ = archive_client
    payload = _recipe(
        source_url="https://example.invalid/soup", description="Fresh", equipment=[["oven"]],
        ingredients=[{"ingredient_name": "Egg", "quantity": "2", "unit": "pcs"}],
        steps=[{"step_number": 1, "instruction": "Cook."}],
    )
    recipe = client.post("/api/recipes", json=payload).json()
    other = client.post("/api/recipes", json=_recipe(title="Other")).json()
    builtin = Recipe(title="Built-in", source_type="howtocook", category="soup")
    db_session.add(builtin)
    db_session.commit()
    result = client.get(EXPORT, params={"ids": builtin.id})
    assert result.status_code == 422 and result.json()["code"] == "recipe_export_not_allowed"
    assert client.get(EXPORT, params={"ids": 99999}).status_code == 404

    path = f"/api/recipes/{recipe['id']}"
    photo = client.post(path + "/photos", files={"file": ("one.png", image_bytes(color="red"))}).json()
    step_photo = client.post(path + "/photos", data={"step_number": 1},
                             files={"file": ("two.png", image_bytes(color="blue"))}).json()
    assert client.patch(f"{path}/photos/{step_photo['id']}", json={"position": 2, "caption": "Step"}).status_code == 200
    assert client.put(path + "/cover", json={"photo_id": step_photo["id"]}).status_code == 200
    original = db_session.get(RecipePhoto, photo["id"])
    db_session.add(RecipePhoto(
        recipe_id=recipe["id"], origin="howtocook", position=1, sha256=original.sha256,
        width=original.width, height=original.height, bytes=original.bytes,
    ))
    db_session.commit()

    all_exported = client.get(EXPORT)
    assert [entry["title"] for entry in _read_manifest(all_exported.content)["recipes"]] == ["Soup", "Other"]
    no_photos = client.get(EXPORT, params={"ids": other["id"], "include_photos": False})
    with ZipFile(BytesIO(no_photos.content)) as archive:
        assert archive.namelist() == ["recipes.json"]

    last = db_session.scalar(select(func.max(ActivityLog.id)))
    exported = client.get(EXPORT, params={"ids": recipe["id"]})
    assert exported.status_code == 200 and exported.headers["content-type"] == "application/zip"
    assert db_session.scalar(select(func.max(ActivityLog.id))) == last
    manifest = _read_manifest(exported.content)
    entry, = manifest["recipes"]
    assert entry["source_url"] == payload["source_url"]
    gallery, step = entry["photos"]
    assert (gallery["group"], gallery["is_cover"], step["group"], step["is_cover"]) == ("gallery", False, "step", True)

    imported = _upload(client, exported.content, on_duplicate="create")
    assert imported.status_code == 200, imported.text
    created, = imported.json()["created"]
    assert created["photo_count"] == 2
    imported_photos = client.get(f"/api/recipes/{created['recipe_id']}/photos").json()
    assert imported_photos["cover_mode"] == "chosen"
    assert db_session.get(RecipePhoto, imported_photos["cover"]["id"]).sha256 == step["file"].split("/")[1][:-4]
    result = client.get(EXPORT, params={"ids": created["recipe_id"]})
    assert _read_manifest(result.content)["recipes"] == manifest["recipes"]
    rows = list(db_session.scalars(select(ActivityLog).where(ActivityLog.id > last)))
    assert {row.action for row in rows} == {"recipe.create", "recipe_photo.create"}
    assert len(rows) == 3 and len({row.operation_id for row in rows}) == 1


def test_export_import_preserves_automatic_cover(archive_client, db_session):
    client, _ = archive_client
    recipe_id = client.post("/api/recipes", json=_recipe()).json()["id"]
    path = f"/api/recipes/{recipe_id}/photos"
    earlier = client.post(path, files={"file": ("one.png", image_bytes(color="red"))}).json()
    later = client.post(path, files={"file": ("two.png", image_bytes(color="blue"))}).json()
    assert client.patch(f"{path}/{earlier['id']}", json={"position": 8}).status_code == 200
    original = client.get(path).json()
    assert original["cover_mode"] == "auto" and original["cover"]["id"] == later["id"]
    original_hash = db_session.get(RecipePhoto, later["id"]).sha256

    exported = client.get(EXPORT, params={"ids": recipe_id}).content
    photos = _read_manifest(exported)["recipes"][0]["photos"]
    assert [(photo["position"], photo["is_cover"]) for photo in photos] == [(8, False), (1, False)]
    imported = _upload(client, exported, on_duplicate="create")
    assert imported.status_code == 200, imported.text
    imported_id = imported.json()["created"][0]["recipe_id"]
    restored = client.get(f"/api/recipes/{imported_id}/photos").json()
    assert restored["cover_mode"] == "auto"
    assert db_session.get(RecipePhoto, restored["cover"]["id"]).sha256 == original_hash
    assert [photo["position"] for photo in restored["photos"]] == [1, 8]


def test_export_without_media_uses_a_manifest_warning(client, monkeypatch):
    monkeypatch.setattr("stock_manager.api.media._directory", None)
    result = client.get(EXPORT)
    assert _read_manifest(result.content)["warnings"] == ["media_unavailable"]


def test_dry_run_and_duplicate_detection_are_against_existing_recipes_only(archive_client, db_session):
    client, root = archive_client
    existing = client.post("/api/recipes", json=_recipe(title="Egg Soup")).json()
    payload = _manifest(_recipe(title="egg\u3000soup"), _recipe(title="New"), _recipe(title="n e w", extra=123))
    before = _count(db_session, ActivityLog)
    response = client.post(IMPORT, params={"dry_run": True}, json=payload)
    assert response.json() == {
        "created": [{"index": 1, "recipe_id": None, "photo_count": 0}, {"index": 2, "recipe_id": None, "photo_count": 0}],
        "skipped": [{"index": 0, "existing_recipe_id": existing["id"]}],
    }
    assert _count(db_session, Recipe) == 1 and _count(db_session, ActivityLog) == before

    image = image_bytes(format="JPEG")
    photo = _photo(image)
    data = _archive(_manifest(_recipe(title="Preview", photos=[photo])), [(photo["file"], image)])
    assert _upload(client, data, dry_run=True).json()["created"][0]["photo_count"] == 1
    assert not list(root.rglob("*.jpg")) and _count(db_session, ActivityLog) == before

    response = client.post(IMPORT, json=payload)
    assert len(response.json()["created"]) == 2
    assert _count(db_session, Recipe) == 3


@pytest.mark.parametrize("entry", ["../outside.jpg", "/absolute.jpg", "nested/recipes.json", "photos/../outside.jpg"])
def test_rejects_unsafe_paths(archive_client, entry):
    client, _ = archive_client
    result = _upload(client, _archive(_manifest(), [(entry, b"fixture")]))
    assert result.status_code == 422 and result.json()["code"] == "import_invalid"


def test_rejects_links_duplicate_entries_and_nested_manifest(archive_client):
    client, _ = archive_client
    link = ZipInfo(f"photos/{'a' * 64}.jpg")
    link.create_system = 3
    link.external_attr = (stat.S_IFLNK | 0o777) << 16
    assert _upload(client, _archive(_manifest(), [(link, b"fixture")])).json()["code"] == "import_invalid"
    with pytest.warns(UserWarning, match="Duplicate name"):
        duplicate = _archive(_manifest(), [("recipes.json", b"{}")])
    assert _upload(client, duplicate).json()["code"] == "import_invalid"
    nested = _archive(_manifest(), manifest_path="folder/recipes.json")
    assert _upload(client, nested).json()["code"] == "import_invalid"


def test_limit_checks_apply_to_uploads_and_before_inflation(archive_client, monkeypatch):
    client, _ = archive_client
    monkeypatch.setattr(recipe_archive, "MAX_JSON_BYTES", 1024)
    bomb_fixture = _archive(_manifest(_recipe(description="x" * 2048)))
    assert len(bomb_fixture) < 1024
    result = _upload(client, bomb_fixture)
    assert result.status_code == 413 and result.json()["code"] == "import_too_large"

    too_much_json = client.post(IMPORT, json=_manifest(_recipe(description="x" * 2048)))
    assert too_much_json.status_code == 413 and too_much_json.json()["code"] == "import_too_large"
    monkeypatch.setattr(recipe_archive, "MAX_ARCHIVE_BYTES", len(bomb_fixture) - 1)
    assert _upload(client, bomb_fixture).json()["params"]["max_bytes"] == len(bomb_fixture) - 1


def test_manifest_decode_caps_the_actual_read(monkeypatch):
    monkeypatch.setattr(recipe_archive, "MAX_JSON_BYTES", 8)

    class BoundedInput(BytesIO):
        def read(self, size=-1):
            assert size == 9
            return super().read(size)

    with pytest.raises(recipe_archive.APIError) as caught:
        recipe_archive._read_manifest(BoundedInput(b"1234567890"))
    assert caught.value.code == "import_too_large"


def test_validation_reports_indexes_and_unsupported_version(client, db_session):
    response = client.post(IMPORT, json=_manifest(_recipe(), {"title": "No category"}, _recipe(equipment=[["no"]])))
    assert response.status_code == 422 and response.json()["code"] == "import_invalid"
    assert response.json()["params"]["errors"] == [
        {"index": 1, "field": "category", "code": "missing"},
        {"index": 2, "field": "equipment", "code": "equipment_unknown"},
    ]
    assert _count(db_session, Recipe) == 0
    assert client.post(IMPORT, json=_manifest(version=2)).json()["code"] == "import_version_unsupported"
    assert client.post(IMPORT, json=_manifest(*[_recipe()] * 201)).json()["code"] == "import_too_large"


@pytest.mark.parametrize("missing", [True, False])
def test_bad_photo_rolls_back_database_files_and_logs(archive_client, db_session, missing):
    client, root = archive_client
    image = image_bytes(format="JPEG")
    good = _photo(image)
    bad = _photo(b"not a photo")
    files = [(good["file"], image)]
    if not missing:
        files.append((bad["file"], b"not a photo"))
    archive = _archive(_manifest(_recipe(photos=[good]), _recipe(title="Broken", photos=[bad])), files)
    response = _upload(client, archive)
    assert response.status_code == 422
    assert response.json()["params"]["errors"] == [{
        "index": 1, "field": "photos.0.file", "code": "photo_file_missing" if missing else "photo_type_unsupported",
    }]
    assert not list(root.rglob("*.jpg"))
    assert all(_count(db_session, model) == 0 for model in (Recipe, RecipePhoto, ActivityLog))
    assert _upload(client, archive, dry_run=True).status_code == 422
    assert not list(root.rglob("*.jpg"))


@pytest.mark.parametrize("dry_run", [False, True])
def test_import_reports_photo_errors_across_recipes(archive_client, db_session, dry_run):
    client, root = archive_client
    wrong_hash = _photo(b"mismatched")
    missing = _photo(b"missing")
    archive = _archive(
        _manifest(_recipe(photos=[wrong_hash]), _recipe(title="Second", photos=[missing])),
        [(wrong_hash["file"], image_bytes(format="JPEG"))],
    )
    response = _upload(client, archive, dry_run=dry_run)
    assert response.status_code == 422
    assert response.json()["params"]["errors"] == [
        {"index": 0, "field": "photos.0.file", "code": "photo_hash_invalid"},
        {"index": 1, "field": "photos.0.file", "code": "photo_file_missing"},
    ]
    assert all(_count(db_session, model) == 0 for model in (Recipe, RecipePhoto, ActivityLog))
    assert not list(root.rglob("*.jpg"))


def test_import_cleans_written_files_if_storage_fails_after_validation(archive_client, db_session, monkeypatch):
    client, root = archive_client
    images = [image_bytes(format="JPEG", color=color) for color in ("red", "blue")]
    photos = [_photo(data) for data in images]
    files = [(photo["file"], data) for photo, data in zip(photos, images, strict=True)]
    archive = _archive(_manifest(_recipe(photos=photos)), files)
    store = recipe_archive.media.store_image

    def fail_second(data, **kwargs):
        if data == images[1]:
            raise recipe_archive.APIError(422, "photo_invalid")
        return store(data, **kwargs)

    monkeypatch.setattr(recipe_archive.media, "store_image", fail_second)
    response = _upload(client, archive)
    assert response.status_code == 422
    assert response.json()["params"]["errors"] == [{"index": 0, "field": "photos.1.file", "code": "photo_invalid"}]
    assert all(_count(db_session, model) == 0 for model in (Recipe, RecipePhoto, ActivityLog))
    assert not list(root.rglob("*.jpg"))


@pytest.mark.parametrize("bad_hash", [False, True])
def test_import_reports_one_limit_error_per_overflowing_photo_group(archive_client, bad_hash):
    client, _ = archive_client
    data = image_bytes(format="JPEG")
    photo = _photo(data, group="step", step_number=1)
    photos = [{**photo, "position": index} for index in range(5)]
    files = [(photo["file"], data)]
    expected = [{"index": 0, "field": "photos.3", "code": "photo_limit_reached"}]
    if bad_hash:
        photos[4]["file"] = _photo(b"wrong hash")["file"]
        files.append((photos[4]["file"], data))
        expected.append({"index": 0, "field": "photos.4.file", "code": "photo_hash_invalid"})
    archive = _archive(_manifest(_recipe(steps=[{"step_number": 1, "instruction": "Cook."}], photos=photos)), files)

    response = _upload(client, archive)
    assert response.status_code == 422
    assert response.json()["params"]["errors"] == expected


def test_create_update_and_archive_share_collection_limits(client):
    recipe = _recipe(
        ingredients=[{"ingredient_name": "Tomato"}] * 200,
        steps=[{"step_number": i, "instruction": "Simmer."} for i in range(1, 201)],
    )
    created = client.post("/api/recipes", json=recipe)
    assert created.status_code == 201
    path = f"/api/recipes/{created.json()['id']}"
    assert client.patch(path, json=recipe).status_code == 200
    manifest = _manifest(recipe)
    assert client.post(IMPORT, json=manifest, params={"dry_run": True}).status_code == 200
    assert _upload(client, _archive(manifest), dry_run=True).status_code == 200

    oversized = {
        **recipe, "ingredients": recipe["ingredients"] + [{"ingredient_name": "Salt"}],
        "steps": recipe["steps"] + [{"step_number": 201, "instruction": "Serve."}],
    }
    for response in (client.post("/api/recipes", json=oversized), client.patch(path, json=oversized)):
        assert response.status_code == 422 and response.json()["code"] == "validation_error"
    oversized_manifest = _manifest(oversized)
    for response in (client.post(IMPORT, json=oversized_manifest), _upload(client, _archive(oversized_manifest))):
        assert response.status_code == 422
        assert response.json()["code"] == "import_invalid"
        assert response.json()["params"]["errors"] == [
            {"index": 0, "field": field, "code": "too_long"} for field in ("ingredients", "steps")
        ]
    stored = client.get(path).json()
    assert len(stored["ingredients"]) == len(stored["steps"]) == 200
