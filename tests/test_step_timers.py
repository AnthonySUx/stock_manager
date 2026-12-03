"""Step timers are computed from instructions in full recipe responses."""

import pytest

from stock_manager.api.models import Recipe, RecipeStep, RecipeTranslation
from stock_manager.api.step_timers import format_step_timer_text, parse_step_timers


@pytest.mark.parametrize("instruction, span, seconds, minimum", [
    ("小火炖 40 分钟", "40 分钟", 2400, None),
    ("焖 20-30 分钟", "20-30 分钟", 1800, 1200),
    ("焖 20–30 分钟", "20–30 分钟", 1800, 1200),
    ("焖 20—30 分钟", "20—30 分钟", 1800, 1200),
    ("焖 20~30 分钟", "20~30 分钟", 1800, 1200),
    ("焖 20～30分钟", "20～30分钟", 1800, 1200),
    ("焖 20 到 30 分钟", "20 到 30 分钟", 1800, 1200),
    ("焖二十至三十分钟", "二十至三十分钟", 1800, 1200),
    ("50 分钟-60 分钟", "50 分钟-60 分钟", 3600, 3000),
    ("炖半小时", "半小时", 1800, None),
    ("炖半个小时", "半个小时", 1800, None),
    ("炖两小时", "两小时", 7200, None),
    ("炖一个半小时", "一个半小时", 5400, None),
    ("炖一个小时", "一个小时", 3600, None),
    ("炖一钟头", "一钟头", 3600, None),
    ("炖 1.5 小时", "1.5 小时", 5400, None),
    ("炖 1 小时 20 分钟", "1 小时 20 分钟", 4800, None),
    ("炖1小时20分钟", "1小时20分钟", 4800, None),
    ("焖十二秒", "十二秒", 12, None),
    ("焖九十九秒", "九十九秒", 99, None),
    ("等 10.5 秒", "10.5 秒", 11, None),
    ("每隔 5 分钟翻一次", "5 分钟", 300, None),
    ("焖五分再翻", "五分", 300, None),
    ("等 10 sec", "10 sec", 10, None),
    ("等 10s", "10s", 10, None),
    ("等 3 min", "3 min", 180, None),
    ("Wait 1 minute", "1 minute", 60, None),
    ("Wait 2 minutes", "2 minutes", 120, None),
    ("Wait 1 hour", "1 hour", 3600, None),
    ("Wait 2 HOURS", "2 HOURS", 7200, None),
    ("Wait 2h", "2h", 7200, None),
    ("Wait 12 hours", "12 hours", 43_200, None),
])
def test_duration_phrases(instruction, span, seconds, minimum):
    assert parse_step_timers(instruction) == [
        {"seconds": seconds, "min_seconds": minimum, "text": span},
    ]


@pytest.mark.parametrize("instruction", [
    "3 天", "3 天后", "隔夜", "冷藏一晚", "1:2 的比例", "200 度",
    "5 秒", "9.9 秒", "12.1 小时", "13 h", "10 s",
    "2 h", "x10s", "2ham", "10sugar", "x2h", "五分熟", "三分之一",
    "焖 5–9 秒", "一百零一分钟", "加热 5 分",
])
def test_ignores_non_timers_and_out_of_range_durations(instruction):
    assert parse_step_timers(instruction) == []


def test_counts_at_most_three_valid_durations_in_order():
    instruction = "加热 5 秒，搅拌 1 分钟 10 秒，再煮 2 min，焖 3 分钟，最后静置 4 分钟。"
    assert parse_step_timers(instruction) == [
        {"seconds": 70, "min_seconds": None, "text": "1 分钟 10 秒"},
        {"seconds": 120, "min_seconds": None, "text": "2 min"},
        {"seconds": 180, "min_seconds": None, "text": "3 分钟"},
    ]


# Step samples from the HowToCook importer fixtures.
@pytest.mark.parametrize("instruction, expected", [
    ("放入预热好的烤箱，200 度烤 15 分钟", [(900, None, "15 分钟")]),
    ("放入蒸锅大火蒸 8 分钟", [(480, None, "8 分钟")]),
    ("小贴士：隔夜可用烤箱回温", []),
    ("盖上锅盖，转中小火炖煮 50 分钟-60 分钟（高压锅则为 40 分钟）", [
        (3600, 3000, "50 分钟-60 分钟"), (2400, None, "40 分钟"),
    ]),
])
def test_howtocook_step_samples(instruction, expected):
    assert parse_step_timers(instruction) == [
        {"seconds": seconds, "min_seconds": lower, "text": text}
        for seconds, lower, text in expected
    ]


def test_detail_create_and_update_compute_timers(client):
    steps = [
        {"step_number": 1, "instruction": "小火炖 40 分钟"},
        {"step_number": 2, "instruction": "拌匀"},
    ]
    created = client.post("/api/recipes", json={
        "title": "汤", "category": "soup", "steps": steps,
    })
    assert created.status_code == 201, created.text
    expected = [
        {**steps[0], "timers": [{"seconds": 2400, "min_seconds": None, "text": "40 分钟"}]},
        {**steps[1], "timers": []},
    ]
    assert created.json()["steps"] == expected

    path = f"/api/recipes/{created.json()['id']}"
    detail = client.get(path)
    assert detail.status_code == 200, detail.text
    assert detail.json()["steps"] == expected

    step = {"step_number": 1, "instruction": "焖 20～30分钟"}
    updated = client.patch(path, json={"steps": [step]})
    assert updated.status_code == 200, updated.text
    assert updated.json()["steps"] == [
        {**step, "timers": [{"seconds": 1800, "min_seconds": 1200, "text": "20～30分钟"}]},
    ]


def test_fork_computes_timers_and_list_keeps_summaries(client, db_session):
    original = Recipe(title="汤", source_type="howtocook", source_name="HowToCook",
                      category="soup")
    original.steps = [RecipeStep(step_number=1, instruction="静置半小时")]
    db_session.add(original)
    db_session.commit()
    original_id = original.id

    fork = client.post(f"/api/recipes/{original_id}/fork")
    assert fork.status_code == 200, fork.text
    assert fork.json()["base_recipe_id"] == original_id
    assert fork.json()["steps"] == [{
        "step_number": 1, "instruction": "静置半小时",
        "timers": [{"seconds": 1800, "min_seconds": None, "text": "半小时"}],
    }]

    response = client.get("/api/recipes")
    assert response.status_code == 200, response.text
    assert {recipe["id"] for recipe in response.json()} == {original_id, fork.json()["id"]}
    assert all("steps" not in recipe and "timers" not in recipe for recipe in response.json())


@pytest.mark.parametrize("locale, expected", [
    ("zh-CN", ("20分钟", "30秒", "10～15分钟", "一个半小时")),
    ("ja", ("20分", "30秒", "10〜15分", "1時間30分")),
    ("en", ("20 min", "30 sec", "10–15 min", "1 hr 30 min")),
])
def test_timer_text_by_locale(locale, expected):
    timers = [(1200, None, "20分钟"), (30, None, "30秒"), (900, 600, "10～15分钟"), (5400, None, "一个半小时")]
    assert tuple(format_step_timer_text(*timer, locale) for timer in timers) == expected


def test_detail_formats_timer_from_source_even_when_step_is_translated(client, db_session):
    recipe = Recipe(
        title="汤", source_type="howtocook", source_sha256="a" * 64,
        steps=[RecipeStep(step_number=1, instruction="炖10～15分钟。")],
    )
    db_session.add(recipe)
    db_session.flush()
    db_session.add(RecipeTranslation(
        recipe_id=recipe.id, locale="ja", title="スープ", steps=["弱火で煮る。"], ingredients=[],
        source_sha256=recipe.source_sha256, translator="human", reviewed=True, lexicon_version=1,
    ))
    db_session.commit()
    path = f"/api/recipes/{recipe.id}"
    for locale, instruction, label in [
        ("zh-CN", "炖10～15分钟。", "10～15分钟"),
        ("ja", "弱火で煮る。", "10〜15分"),
        ("en", "炖10～15分钟。", "10–15 min"),
    ]:
        response = client.get(path, params={"locale": locale})
        assert response.is_success, response.text
        assert response.json()["steps"] == [{
            "step_number": 1, "instruction": instruction,
            "timers": [{"seconds": 900, "min_seconds": 600, "text": label}],
        }]
