FROM python:3.11-slim AS dependencies

WORKDIR /build
COPY pyproject.toml .
# Use the same runtime dependency list as the Python package.
RUN python -m venv /opt/venv \
    && python -c 'import tomllib; print(*tomllib.load(open("pyproject.toml", "rb"))["project"]["dependencies"], sep="\n")' \
        > /tmp/runtime-requirements.txt \
    && /opt/venv/bin/pip install --no-cache-dir -r /tmp/runtime-requirements.txt

FROM python:3.11-slim

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

RUN groupadd --gid 10001 stock-manager \
    && useradd --uid 10001 --gid stock-manager --no-create-home --shell /usr/sbin/nologin stock-manager \
    && install -d -o stock-manager -g stock-manager /var/lib/stock-manager/media

WORKDIR /app
COPY --from=dependencies /opt/venv /opt/venv
COPY stock_manager/ stock_manager/
COPY migrations/ migrations/
COPY alembic.ini .
COPY scripts/ scripts/

USER stock-manager
EXPOSE 8000
HEALTHCHECK --interval=15s --timeout=5s --start-period=15s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=3).close()"]

CMD ["uvicorn", "stock_manager.api.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1"]
