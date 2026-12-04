# Documentation

Stock Manager is a SwiftUI app for iPhone and iPad with a FastAPI server and a
MySQL database. These pages are for people who run the server themselves or
work on the code.

```
iPhone / iPad (SwiftUI) ──HTTPS──▶ Caddy ──▶ FastAPI ──▶ MySQL
                                               └──▶ AI provider (optional)
```

## Run it

- [Mac quick start](app/mac-quickstart.md): the whole stack on one Mac, for development or personal self-hosting
- [Production deployment](app/deploy.md): an Ubuntu server with Docker, Caddy and backups
- [Server configuration](app/setup.md): environment variables, authentication, migrations, recipe import
- [Troubleshooting](app/troubleshooting.md)
- [iOS app](../ios/README.md): building, testing, demo households and localization

## How the server behaves

Each page describes one area of the API and the rules behind it.

| Page | Covers |
|---|---|
| [Stock and shopping](app/features.md) | Stock, categories, the shopping list, expiry reminders, settings, cleanup |
| [AI intake](app/intake.md) | Turning text, speech and photos into a stock draft |
| [Recipes](app/recipes.md) | Library, recommendations, cooking, Explore, photos, AI settings |
| [Recipe translations](app/recipe-translations.md) | Japanese and English versions of HowToCook recipes |
| [Ingredients](app/ingredients.md) | The three-language ingredient lexicon used for matching |
| [Family](app/family.md) | Members, meal plans, wishes, activity, recently deleted |
| [Calendar](app/calendar.md) | Per-day summary of cooking, shopping and meals |
| [Dining notes](app/dining-notes.md) | Dishes eaten outside the household |
| [Accounts](app/accounts.md) | Email accounts, sessions, spaces and invitations |
| [API errors](app/errors.md) | Error format and every error code |

With `API_DOCS_ENABLED=true`, the running server also serves interactive API
documentation at `/docs`.

## Code layout

```
stock_manager/api/     FastAPI app: routers/, models.py, *_services.py, *_schemas.py
stock_manager/data/    Ingredient lexicon, unit table, recipe translations
migrations/            Alembic migrations
scripts/               Recipe import, translation sync, backups, server launcher
ios/StockManager/      SwiftUI app
tests/                 Server tests (pytest)
```

## Command-line tool

The original [command-line tool](cli.md) still works. It uses its own SQLite
file and does not share data with the app or server.
