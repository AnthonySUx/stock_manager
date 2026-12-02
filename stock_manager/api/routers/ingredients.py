"""Read-only ingredient dictionary for authenticated clients."""

from fastapi import APIRouter, Request
from fastapi.responses import JSONResponse, Response

from stock_manager.api.ingredient_lexicon import Document, get_lexicon

router = APIRouter()


@router.get("/lexicon", response_model=Document, responses={304: {"description": "Not modified"}})
def read_lexicon(request: Request):
    lexicon = get_lexicon()
    version_tag = f'"{lexicon.version}"'
    # A weak ETag stays the same across Caddy's content encodings.
    headers = {"ETag": f"W/{version_tag}", "Cache-Control": "private, no-cache"}
    # If-None-Match uses weak comparison for GET, even when our ETag is strong.
    tags = (
        tag.strip().removeprefix("W/")
        for value in request.headers.getlist("if-none-match")
        for tag in value.split(",")
    )
    if any(tag in (version_tag, "*") for tag in tags):
        return Response(status_code=304, headers=headers)
    # Caddy's existing JSON encoder negotiates gzip without compressing SSE.
    return JSONResponse(lexicon.document.model_dump(mode="json", exclude_unset=True), headers=headers)
