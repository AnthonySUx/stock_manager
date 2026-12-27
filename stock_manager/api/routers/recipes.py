"""FastAPI router for recipe features."""
import asyncio
import contextlib
import json
import logging
import re
from tempfile import SpooledTemporaryFile
from typing import Annotated, Literal, Optional

from fastapi import APIRouter, Depends, Header, Query, Request, Response
from fastapi.responses import StreamingResponse
from sqlalchemy.orm import Session
from starlette.background import BackgroundTask
from starlette.concurrency import run_in_threadpool

from stock_manager.api import activity, ai_client
from stock_manager.api.ai_job_schemas import JobAccepted
from stock_manager.api.ai_job_services import submit_job
from stock_manager.api.auth import AuthContext, require_auth
from stock_manager.api.cross_space import CrossSpaceAuth, CrossSpaceRequest
from stock_manager.api.space_scope import use_space

from stock_manager.api.rate_limit import require_ai_quota
from stock_manager.api.members import ActivityActor
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.db import get_session
from stock_manager.api.equipment_services import (
    get_household_equipment,
    get_recipe_read_context,
    load_recipe_equipment,
    missing_equipment,
)
from stock_manager.api.errors import APIError
from stock_manager.api.localization import display_language_preference, display_locale, household_locale
from stock_manager.api.recipe_translations import aligned_translation, display_fields, load_translations, translate_ingredients
from stock_manager.api.photo_schemas import RecipeCover
from stock_manager.api.photo_services import load_covers
from stock_manager.api import recipe_archive
from stock_manager.api.recipe_schemas import (
    AIWarning,
    ConsumePreviewResponse,
    CookPreviewRequest,
    CookPreviewResponse,
    CookRecipeRequest,
    CookRecipeResponse,
    IngredientResponse,
    ExploreIdea,
    ExploreRequest,
    ExploreResponse,
    ExpandRequest,
    ExpandResponse,
    MissingToRestockRequest,
    MissingToRestockResponse,
    RecipeCreate,
    RecipeDraft,
    RecipeRecommendation,
    RecipeRecommendationResponse,
    RecipeResponse,
    RecipeSummary,
    RecipeUpdate,
    SourceResponse,
)
from stock_manager.api.recipe_services import (
    add_favorite,
    add_recipe_gaps_to_restock,
    copy_recipe,
    create_recipe,
    delete_recipe,
    fork_recipe,
    get_cook_preview,
    get_recipe,
    get_recipe_flags,
    get_recipes,
    get_recommendations,
    has_been_cooked,
    is_favorite,
    load_explore_inventory as _load_explore_inventory,
    recipe_draft_hash,
    remove_favorite,
    update_recipe,
)
from stock_manager.api.restock_responses import restock_responses
from stock_manager.api.recipe_text_services import RecipeTextRequest
from stock_manager.api.routers.ai_jobs import JobRunner
from stock_manager.api.step_timers import parse_step_timers
from stock_manager.api.space_scope import missing_id_status, require_visible_ids
from stock_manager.api.uploads import read_recipe_archive

router = APIRouter(route_class=WriteRoute, tags=["Recipes"])
logger = logging.getLogger(__name__)


HOWTOCOOK_SOURCE = SourceResponse(
    name="HowToCook",
    url="https://github.com/Anduin2017/HowToCook",
    license="The Unlicense",
    notice=(
        "Some recipe data is imported from Anduin2017/HowToCook "
        "(https://github.com/Anduin2017/HowToCook), which is released "
        "under The Unlicense. See https://unlicense.org/ for details."
    ),
)


def _display_language(
    response: Response, locale: str | None = Query(None), accept_language: str | None = Header(None),
) -> str | None:
    response.headers.append("Vary", "Accept-Language")
    return display_language_preference(locale, accept_language)


RequestedLanguage = Annotated[str | None, Depends(_display_language)]


def _reader_language(db: Session, requested: str | None) -> str:
    return requested or display_locale(None, None, household_locale(db))


def _recipe_ingredients(recipe) -> list[IngredientResponse]:
    return [
        IngredientResponse.from_row(ingredient, recipe.source_path)
        for ingredient in sorted(recipe.ingredients, key=lambda row: (row.sort_order, row.id))
    ]


def _recipe_to_summary(
    recipe, favorite_ids: set[int], cooked_ids: set[int], cover: RecipeCover,
    equipment: list[list[str]], owned: set[str] | None, language, translation,
) -> RecipeSummary:
    ingredients = _recipe_ingredients(recipe)
    translation = aligned_translation(translation, ingredients)
    return RecipeSummary(
        created_by_member_id=recipe.created_by_member_id, created_by=recipe.created_by,
        id=recipe.id, source_type=recipe.source_type, source_name=recipe.source_name,
        category=recipe.category, difficulty=recipe.difficulty,
        cook_time_minutes=recipe.cook_time_minutes, is_user_created=recipe.is_user_created,
        base_recipe_id=recipe.base_recipe_id, is_favorite=recipe.id in favorite_ids,
        has_been_cooked=recipe.id in cooked_ids,
        equipment=equipment, missing_equipment=missing_equipment(equipment, owned),
        ingredients=translate_ingredients(ingredients, translation),
        **{"title": recipe.title, **display_fields(language, recipe.title, translation)},
        created_at=recipe.created_at, updated_at=recipe.updated_at, cover=cover.cover, cover_mode=cover.cover_mode,
    )


def _recipe_to_response(recipe, db: Session, language: str = "zh-CN") -> RecipeResponse:
    cover = load_covers(db, [recipe.id]).get(recipe.id, RecipeCover())
    equipment = load_recipe_equipment(db, [recipe.id]).get(recipe.id, [])
    codes, configured = get_household_equipment(db)
    translation = load_translations(db, [recipe.id], language).get(recipe.id) if recipe.source_type == "howtocook" else None
    ingredients = _recipe_ingredients(recipe)
    translation = aligned_translation(translation, ingredients)
    steps = recipe.steps
    if translation and len(translation.steps) != len(steps):
        translation = None
    return RecipeResponse(
        created_by_member_id=recipe.created_by_member_id, created_by=recipe.created_by,
        equipment=equipment, missing_equipment=missing_equipment(equipment, set(codes) if configured else None),
        id=recipe.id, source_type=recipe.source_type, source_name=recipe.source_name,
        source_url=recipe.source_url, source_path=recipe.source_path,
        license_name=recipe.license_name, category=recipe.category,
        **{"title": recipe.title, **display_fields(language, recipe.title, translation)},
        description=recipe.description, difficulty=recipe.difficulty,
        servings=recipe.servings, cook_time_minutes=recipe.cook_time_minutes,
        raw_markdown=recipe.raw_markdown, is_user_created=recipe.is_user_created,
        base_recipe_id=recipe.base_recipe_id, is_favorite=is_favorite(db, recipe.id),
        has_been_cooked=has_been_cooked(db, recipe.id),
        ingredients=translate_ingredients(ingredients, translation),
        steps=[
            {
                "step_number": step.step_number,
                "instruction": translation.steps[index] if translation else step.instruction,
                "timers": parse_step_timers(step.instruction, locale=language),
            }
            for index, step in enumerate(steps)
        ],
        created_at=recipe.created_at, updated_at=recipe.updated_at,
        cover=cover.cover, cover_mode=cover.cover_mode,
    )


@router.get("/sources", response_model=list[SourceResponse])
def list_sources():
    return [HOWTOCOOK_SOURCE]


@router.get("", response_model=list[RecipeSummary])
def list_recipes(
    requested_language: RequestedLanguage,
    source_type: Optional[str] = Query(None, pattern="^(howtocook|user|ai_saved)$"),
    category: Optional[str] = None, query: Optional[str] = None,
    favorite_only: bool = False, cookable_only: bool = False, limit: int = Query(20, ge=1, le=100),
    offset: int = Query(0, ge=0), db: Session = Depends(get_session),
):
    codes, configured, fallback_locale = get_recipe_read_context(db)
    language = display_locale(requested_language, None, fallback_locale)
    recipes = get_recipes(db, display_language=language, source_type=source_type, category=category,
        query=query, favorite_only=favorite_only, cookable_only=cookable_only, limit=limit, offset=offset)
    # Flags for the whole page in two queries, not two per recipe (#48).
    recipe_ids = [r.id for r in recipes]
    favorite_ids, cooked_ids = get_recipe_flags(db, recipe_ids)
    if not recipe_ids:
        return []
    covers = load_covers(db, recipe_ids)
    equipment = load_recipe_equipment(db, recipe_ids)
    owned = set(codes) if configured else None
    empty = RecipeCover()
    translations = load_translations(db, (r.id for r in recipes if r.source_type == "howtocook"), language)
    return [
        _recipe_to_summary(
            r, favorite_ids, cooked_ids, covers.get(r.id, empty), equipment.get(r.id, []), owned,
            language, translations.get(r.id),
        )
        for r in recipes
    ]


@router.get("/recommendations", response_model=RecipeRecommendationResponse)
def rule_recommendations(
    requested_language: RequestedLanguage,
    limit: int = Query(10, ge=1, le=50),
    scene: Literal["all", "breakfast", "meal", "dessert_drink"] = Query(
        "all", description="breakfast | meal (lunch/dinner) | dessert_drink | all"
    ),
    db: Session = Depends(get_session),
):
    """Refresh inventory status and score recipes using recent cooking history."""
    results = get_recommendations(
        db, limit=limit, scene=scene, include_ingredients=True, localize_display=True, requested_language=requested_language,
    )
    covers = load_covers(db, [row["recipe_id"] for row in results])
    empty = RecipeCover()
    recommendations = []
    for row in results:
        cover = covers.get(row["recipe_id"], empty)
        recommendations.append(RecipeRecommendation(**row, cover=cover.cover, cover_mode=cover.cover_mode))
    return RecipeRecommendationResponse(source_notice=HOWTOCOOK_SOURCE.notice, recommendations=recommendations)


async def _prepare_explore(db: Session, data: ExploreRequest, accept_language: Optional[str], query_locale: str | None):
    """Inventory, locale and prompt inputs for Explore; raises 400 for bad ids."""
    from starlette.concurrency import run_in_threadpool
    from stock_manager.api.localization import resolve_locale

    structured = data.structured.model_dump() if data.structured else None
    selected_ids = (structured or {}).get("inventory_item_ids") or []

    inv_dicts, bad_ids, setting_locale = await run_in_threadpool(
        _load_explore_inventory, db, selected_ids
    )
    if bad_ids:
        raise APIError(
            missing_id_status(db, 400), "recipe_inventory_invalid",
            f"Inventory items not found or not usable for recipes: {bad_ids}",
        )
    locale, warnings = resolve_locale(data.locale, accept_language, setting_locale)
    language = display_locale(query_locale or data.locale, accept_language, setting_locale)
    recipes, localized = await run_in_threadpool(_load_recipe_titles, db, language, locale)
    # ExploreRequest guarantees exactly one of structured / natural_language is set.
    return {
        "inventory_items": inv_dicts, "structured": structured,
        "natural_language": data.natural_language, "locale": locale, "warnings": warnings,
        "recipes": recipes,
    }, localized


def _load_recipe_titles(db: Session, language: str, generated_language: str):
    """Index both source titles and current translations for Explore linking."""
    from stock_manager.api.models import Recipe

    rows = db.query(Recipe.id, Recipe.title, Recipe.source_type).all()
    builtin_ids = [row.id for row in rows if row.source_type == "howtocook"]
    translations = load_translations(db, builtin_ids, language)
    titles = [(row.id, row.title) for row in rows]
    titles.extend((key, row.title) for key, row in translations.items())
    if generated_language != language:
        matching = load_translations(db, builtin_ids, generated_language)
        titles.extend((key, row.title) for key, row in matching.items())
    fields = {row.id: display_fields(language, row.title, translations.get(row.id)) for row in rows}
    return titles, fields


def _localize_explore_idea(idea: dict, fields: dict[int, dict]) -> dict:
    return {**idea, **fields.get(idea.get("recipe_id"), {})}


@router.post("/explore", response_model=ExploreResponse, dependencies=[Depends(require_ai_quota)])
async def explore_recipes_endpoint(
    data: ExploreRequest,
    response: Response,
    locale: str | None = Query(None),
    db: Session = Depends(get_session),
    accept_language: Optional[str] = Header(None),
):
    """Generate cooking ideas from inventory with structured or free-text input.

    `structured.inventory_item_ids` limits the inventory sent to the AI; unknown
    or ineligible ids return 400. DB work runs in a threadpool so the event
    loop is not blocked while the AI call is awaited.

    Output language: `locale`, else the household `default_locale`, else
    Accept-Language, else zh-CN (#65).

    The same validated ideas as `/explore/stream`, returned together.
    """
    from stock_manager.api.explore_services import explore_ideas

    response.headers.append("Vary", "Accept-Language")
    arguments, fields = await _prepare_explore(db, data, accept_language, locale)
    result = await explore_ideas(**arguments)
    return {**result, "ideas": [_localize_explore_idea(idea, fields) for idea in result["ideas"]]}


# Seconds between keep-alive comments on /explore/stream.
SSE_HEARTBEAT_SECONDS = 10.0


def _sse(event: str, data) -> str:
    return f"event: {event}\ndata: {json.dumps(data, ensure_ascii=False)}\n\n"


async def _explore_events(events, path: str, fields: dict[int, dict] | None = None):
    """Server-sent events for /explore/stream, with a heartbeat while the AI
    is busy. Ideas are re-checked against ExploreIdea before they are sent."""
    queue: asyncio.Queue = asyncio.Queue()

    async def pump() -> None:
        try:
            async for item in events:
                await queue.put(item)
            await queue.put(None)
        except Exception as exc:  # sent as an `error` event below
            await queue.put(exc)

    task = asyncio.create_task(pump())
    try:
        while True:
            try:
                item = await asyncio.wait_for(queue.get(), SSE_HEARTBEAT_SECONDS)
            except asyncio.TimeoutError:
                yield ": ping\n\n"
                continue
            if item is None:
                return
            if isinstance(item, Exception):
                if isinstance(item, ai_client.AIError):
                    ai_client.log_ai_error("POST", path, item)
                    yield _sse("error", {"code": item.code})
                else:
                    logger.error("POST %s failed", path, exc_info=item)
                    yield _sse("error", {"code": "internal_error"})
                return
            kind, value = item
            if kind == "idea":
                value = ExploreIdea.model_validate(_localize_explore_idea(value, fields or {})).model_dump(mode="json")
            elif kind == "done":
                value = {**value, "warnings": [AIWarning.model_validate(w).model_dump() for w in value["warnings"]]}
            yield _sse(kind, value)
    finally:
        if not task.done():
            task.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await task
        await events.aclose()


@router.post(
    "/explore/stream",
    dependencies=[Depends(require_ai_quota)],
    response_class=StreamingResponse,
    responses={200: {"content": {"text/event-stream": {}},
                     "description": "Server-sent events: idea*, then done or error"}},
)
async def explore_stream_endpoint(
    request: Request,
    data: ExploreRequest,
    locale: str | None = Query(None),
    db: Session = Depends(get_session),
    accept_language: Optional[str] = Header(None),
):
    """Explore, streamed: each idea is sent as soon as it has passed validation.

    Events (`text/event-stream`):
    - `idea`: one ExploreIdea, already validated (nothing unvalidated is sent);
    - `done`: `{mode, input_mode, locale, warnings, count}`, last event on success;
    - `error`: `{code}` (`ai_upstream_error`) when no idea could be produced.
    A `: ping` comment is sent every 10 s while the AI is working.

    Problems known before the AI is called keep their status codes: 400 for
    bad inventory ids, 422 for a bad body, 503 when AI is not configured.
    """
    from stock_manager.api.explore_services import explore_stream

    if not ai_client.is_available():
        raise ai_client.AIUnavailableError("AI is not configured")
    arguments, fields = await _prepare_explore(db, data, accept_language, locale)
    return StreamingResponse(
        _explore_events(explore_stream(**arguments), request.url.path, fields),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no", "Vary": "Accept-Language"},
    )


@router.post("/explore/expand", response_model=ExpandResponse, dependencies=[Depends(require_ai_quota)])
async def explore_expand_endpoint(
    data: ExpandRequest,
    response: Response,
    db: Session = Depends(get_session),
    accept_language: Optional[str] = Header(None),
):
    """Expand an idea into a recipe draft (not saved).

    The prompt lists recipe-eligible inventory with units, so the draft can
    reuse stock names and units (#65, #66 part 5). Locale as for Explore.
    """
    from starlette.concurrency import run_in_threadpool
    from stock_manager.api.explore_services import expand_to_recipe_draft
    from stock_manager.api.localization import resolve_locale

    from stock_manager.api.models import Recipe

    await run_in_threadpool(
        require_visible_ids, db, Recipe, [data.idea.recipe_id], code="recipe_not_found", detail="Recipe not found",
    )
    inv_dicts, _, setting_locale = await run_in_threadpool(_load_explore_inventory, db, [])
    locale, warnings = resolve_locale(data.locale, accept_language, setting_locale)
    result = await expand_to_recipe_draft(
        data.idea.model_dump(), inventory_items=inv_dicts, locale=locale, warnings=warnings
    )
    draft = RecipeDraft.model_validate(result["recipe_draft"])
    response.headers.append("Vary", "Accept-Language")
    return {**result, "recipe_draft": draft, "draft_hash": recipe_draft_hash(draft)}


@router.post("/parse-text-jobs", response_model=JobAccepted, status_code=202)
async def submit_recipe_text_job(
    data: RecipeTextRequest, request: Request, actor: ActivityActor, runner: JobRunner,
    auth: Annotated[AuthContext, Depends(require_auth)],
    db: Session = Depends(get_session), accept_language: str | None = Header(None),
):
    if not ai_client.get_config().available:
        raise ai_client.AIUnavailableError("AI is not configured")
    payload = {"payload": data.model_dump(mode="json"), "language": accept_language}
    limiter = request.app.state.ai_rate_limiter
    token = auth.quota_key
    await run_in_threadpool(limiter.ensure_daily_rows, db, token)
    job_id = await run_in_threadpool(
        submit_job, db, "recipe_parse", payload, member=actor.member, operation_id=actor.operation_id,
        limiter=limiter, token=token,
    )
    runner.schedule(job_id)
    return JobAccepted(job_id=job_id)


@router.post("/cook-preview", response_model=CookPreviewResponse)
def cook_preview_endpoint(data: CookPreviewRequest, requested_language: RequestedLanguage, db: Session = Depends(get_session)):
    """Preview several recipes against the same stock pool."""
    return get_cook_preview(
        db, data.recipe_ids, requested_language=requested_language, cook_id=str(data.cook_id) if data.cook_id else None,
    )


@router.get("/{recipe_id}/consume-preview", response_model=ConsumePreviewResponse)
def consume_preview_endpoint(
    recipe_id: int, requested_language: RequestedLanguage,
    db: Session = Depends(get_session),
):
    """Preview which inventory items would be consumed for a recipe."""
    from stock_manager.api.recipe_services import get_consume_preview as _preview
    result = _preview(db, recipe_id, requested_language=requested_language)
    if result is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return result


@router.post(
    "/{recipe_id}/missing-to-restock", response_model=MissingToRestockResponse,
    response_model_exclude_unset=True,
)
def missing_to_restock_endpoint(
    recipe_id: int, actor: ActivityActor, requested_language: RequestedLanguage, data: MissingToRestockRequest | None = None, db: Session = Depends(get_session),
):
    """Queue missing ingredients and optionally mark them needed now."""
    result = add_recipe_gaps_to_restock(
        db, recipe_id, needed_now=data.needed_now if data else False, member=actor.member,
        operation_id=actor.operation_id, requested_language=requested_language,
    )
    if result is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return {**result, "created": restock_responses(db, result["created"])}


@router.post(
    "/{recipe_id}/cook", response_model=CookRecipeResponse, response_model_exclude_unset=True,
)
@retryable
def cook_recipe_endpoint(
    recipe_id: int,
    data: CookRecipeRequest,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    """Mark a recipe as cooked and optionally consume inventory items."""
    from stock_manager.api.recipe_services import cook_recipe_and_consume as _cook
    consume_dicts = [
        {"item_id": ci.item_id, "quantity": ci.quantity, "ingredient_name": ci.ingredient_name}
        for ci in data.consume_items
    ]
    result = _cook(
        db, recipe_id, consume_dicts, notes=data.notes,
        add_depleted_to_restock=data.add_depleted_to_restock, meal_id=data.meal_id,
        cook_id=str(data.cook_id) if data.cook_id else None, dish_index=data.dish_index,
        member=actor.member, operation_id=actor.operation_id,
    )
    if result is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return CookRecipeResponse(
        message="Recipe marked as cooked" + (" and inventory consumed" if consume_dicts else ""),
        recipe_id=result["recipe_id"],
        usage_history_id=result["usage_history_id"],
        title=result["title"],
        consumed_items=result["consumed_items"],
        lines=result["lines"],
        notes=result.get("notes"),
        cooked_by_member_id=activity.actor_member_id(actor.member), cooked_by=actor.member,
    )


@router.get("/export", response_class=StreamingResponse, responses={200: {"content": {"application/zip": {}}}})
def export_recipes_endpoint(
    ids: str | None = Query(None), include_photos: bool = True, db: Session = Depends(get_session),
):
    selected = None
    if ids is not None:
        tokens = [token.strip() for token in ids.split(",")]
        if any(not re.fullmatch(r"[0-9]{1,19}", token) or not 0 < int(token) <= 2**63 - 1 for token in tokens):
            raise APIError(422, "validation_error", "ids must be a comma-separated list of positive integers")
        selected = list(dict.fromkeys(map(int, tokens)))
    output = SpooledTemporaryFile(max_size=1024 * 1024)
    try:
        recipe_archive.export_recipes(db, output, selected, include_photos)
        output.seek(0)
    except BaseException:
        output.close()
        raise
    return StreamingResponse(
        iter(lambda: output.read(64 * 1024), b""), media_type="application/zip",
        headers={"Content-Disposition": 'attachment; filename="recipes.zip"'},
        background=BackgroundTask(output.close),
    )


@router.post("/import", response_model=recipe_archive.ImportResult)
async def import_recipes_endpoint(
    request: Request, actor: ActivityActor, dry_run: bool = False,
    on_duplicate: Literal["skip", "create"] = "skip", db: Session = Depends(get_session),
):
    media_type = request.headers.get("content-type", "").partition(";")[0].strip().lower()
    packed = media_type == "multipart/form-data"
    if not packed and media_type != "application/json":
        raise APIError(415, "unsupported_media_type", "Expected JSON or a multipart ZIP upload")
    with SpooledTemporaryFile(max_size=1024 * 1024) as upload:
        if packed:
            limit = recipe_archive.MAX_ARCHIVE_BYTES
            await read_recipe_archive(request, upload, limit, lambda: recipe_archive.too_large(limit))
        else:
            async for chunk in request.stream():
                if upload.tell() + len(chunk) > recipe_archive.MAX_JSON_BYTES:
                    raise recipe_archive.too_large(recipe_archive.MAX_JSON_BYTES)
                upload.write(chunk)
        upload.seek(0)
        return await run_in_threadpool(
            recipe_archive.import_recipes, db, upload, packed=packed, dry_run=dry_run, on_duplicate=on_duplicate,
            member=actor.member, operation_id=actor.operation_id,
        )


@router.get("/{recipe_id}", response_model=RecipeResponse)
def get_recipe_endpoint(recipe_id: int, requested_language: RequestedLanguage, db: Session = Depends(get_session)):
    recipe = get_recipe(db, recipe_id)
    if recipe is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return _recipe_to_response(recipe, db, _reader_language(db, requested_language))


@router.post("", response_model=RecipeResponse, status_code=201)
@retryable
def create_recipe_endpoint(data: RecipeCreate, actor: ActivityActor, db: Session = Depends(get_session)):
    source_type = "user"
    if data.ai_draft_hash is not None and data.ai_draft_hash == recipe_draft_hash(data):
        source_type = "ai_saved"
    return _recipe_to_response(create_recipe(db, data, source_type=source_type, member=actor.member, operation_id=actor.operation_id), db)


@router.patch("/{recipe_id}", response_model=RecipeResponse)
def update_recipe_endpoint(recipe_id: int, data: RecipeUpdate, actor: ActivityActor, db: Session = Depends(get_session)):
    recipe = update_recipe(db, recipe_id, data, member=actor.member, operation_id=actor.operation_id)
    if recipe is None:
        raise APIError(404, "recipe_not_editable", "Recipe not found or not editable")
    return _recipe_to_response(recipe, db)


@router.delete("/{recipe_id}")
def delete_recipe_endpoint(recipe_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    if not delete_recipe(db, recipe_id, member=actor.member, operation_id=actor.operation_id):
        raise APIError(404, "recipe_not_deletable", "Recipe not found or not deletable")
    return {"message": "Recipe deleted"}


@router.post("/{recipe_id}/fork", response_model=RecipeResponse)
@retryable
def fork_recipe_endpoint(recipe_id: int, actor: ActivityActor, requested_language: RequestedLanguage, db: Session = Depends(get_session)):
    recipe = fork_recipe(
        db, recipe_id, member=actor.member, operation_id=actor.operation_id,
        display_language=_reader_language(db, requested_language),
    )
    if recipe is None:
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return _recipe_to_response(recipe, db)


@router.post("/{recipe_id}/copy", response_model=RecipeResponse, status_code=201)
@retryable
def copy_recipe_endpoint(
    recipe_id: int, data: CrossSpaceRequest, auth: CrossSpaceAuth, actor: ActivityActor,
    requested_language: RequestedLanguage,
    db: Session = Depends(get_session),
):
    copied_id = copy_recipe(
        db, recipe_id, auth, data.target_space_id, actor.operation_id,
        display_language=_reader_language(db, requested_language),
    )
    with use_space(db, data.target_space_id):
        return _recipe_to_response(get_recipe(db, copied_id), db)


@router.post("/{recipe_id}/favorite")
def add_favorite_endpoint(recipe_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    if not add_favorite(db, recipe_id, member=actor.member, operation_id=actor.operation_id):
        raise APIError(404, "recipe_not_found", "Recipe not found")
    return {"message": "Recipe favorited"}


@router.delete("/{recipe_id}/favorite")
def remove_favorite_endpoint(recipe_id: int, actor: ActivityActor, db: Session = Depends(get_session)):
    if not remove_favorite(db, recipe_id, member=actor.member, operation_id=actor.operation_id):
        raise APIError(404, "favorite_not_found", "Favorite not found")
    return {"message": "Favorite removed"}
