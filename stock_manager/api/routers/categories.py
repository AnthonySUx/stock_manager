"""Categories REST API router."""

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from stock_manager.api import schemas
from stock_manager.api.members import ActivityActor
from stock_manager.api.idempotency import WriteRoute, retryable
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.category_services import (
    create_category,
    delete_category,
    get_category,
    get_category_tree,
    get_categories_flat,
    update_category,
)

router = APIRouter(route_class=WriteRoute)


@router.get('', response_model=list[schemas.CategoryTreeResponse])
def list_categories_tree(db: Session = Depends(get_session)):
    return get_category_tree(db)


@router.get('/flat', response_model=list[schemas.CategoryResponse])
def list_categories_flat(db: Session = Depends(get_session)):
    return get_categories_flat(db)


@router.get('/{category_id}', response_model=schemas.CategoryResponse)
def get_category_endpoint(category_id: int, db: Session = Depends(get_session)):
    cat = get_category(db, category_id)
    if cat is None:
        raise APIError(404, "category_not_found", "Category not found")
    return cat


@router.post('', response_model=schemas.CategoryResponse, status_code=201)
@retryable
def create_category_endpoint(
    payload: schemas.CategoryCreate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    try:
        return create_category(db, payload.model_dump(), member=actor.member, operation_id=actor.operation_id)
    except ValueError as e:
        raise APIError(400, "invalid_category", str(e))


@router.patch('/{category_id}', response_model=schemas.CategoryResponse)
def update_category_endpoint(
    category_id: int,
    payload: schemas.CategoryUpdate,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    try:
        result = update_category(db, category_id, payload.model_dump(exclude_unset=True), member=actor.member, operation_id=actor.operation_id)
    except ValueError as e:
        raise APIError(400, "invalid_category", str(e))
    if result is None:
        raise APIError(404, "category_not_found", "Category not found")
    return result


@router.delete('/{category_id}', response_model=schemas.MessageResponse)
def delete_category_endpoint(
    category_id: int,
    actor: ActivityActor,
    db: Session = Depends(get_session),
):
    try:
        ok = delete_category(db, category_id, member=actor.member, operation_id=actor.operation_id)
    except ValueError as e:
        raise APIError(409, "category_delete_conflict", str(e))
    if not ok:
        raise APIError(404, "category_not_found", "Category not found")
    return {'message': 'Category deleted'}
