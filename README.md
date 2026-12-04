<div align="center">

# Stock Manager

**What's at home, what to cook tonight, what to buy next — shared by the whole family.**

English · [日本語](README.ja.md) · [简体中文](README.zh-CN.md)

[Run it on a Mac](docs/app/mac-quickstart.md) · [Docs](docs/app.md)

</div>

<p align="center">
  <img src="docs/assets/screens/en-home.webp" width="200" alt="Home screen with items to handle today and today's menu">
  <img src="docs/assets/screens/en-inventory.webp" width="200" alt="Stock list grouped by expiry">
  <img src="docs/assets/screens/en-shopping.webp" width="200" alt="Shopping list with restock suggestions">
  <img src="docs/assets/screens/en-recipes.webp" width="200" alt="Recipe library showing what is in stock">
</p>

Stock Manager is a native iPhone and iPad app with a small self-hosted server. A household signs in once, and every member sees the same pantry, shopping list and recipes.

## What it does

- **Pantry**: Track quantity, location, owner and expiry date. Items that are expired, expiring soon or running low are listed first.
- **AI intake**: Type a sentence, record your voice, or photograph a receipt. The server turns it into a draft list, and you confirm the whole batch at once.
- **Shopping**: Missing recipe ingredients and low stock are added to the list. When you mark items as bought, they go straight into stock.
- **Recipes**: About 370 home-style recipes from [HowToCook](https://github.com/Anduin2017/HowToCook), plus your own. Each one shows what you already have and what is missing.
- **What can I cook today**: Recommendations that use up food close to its expiry date, filtered by the equipment you own.
- **Explore**: Describe a craving, and the AI suggests dishes. Save any idea as a recipe draft.
- **Cooking mode**: A step-by-step view with several timers running at once. When you finish, the ingredients are deducted from stock.
- **Family**: One household account, with a profile and an optional 4-digit PIN for each member. Today's menu, reactions and an activity log.
- **Three languages**: 简体中文, 日本語 and English. Units are translated too, so 2 斤 shows as `2 jin (1000 g)` in English. Names you type stay as you wrote them.

Want to look around first? On the welcome screen, choose the offline demo household.

## How it fits together

```mermaid
flowchart LR
    App["iPhone / iPad<br/>SwiftUI"] -->|HTTPS| Caddy
    Caddy --> API["FastAPI"]
    API --> DB[("MySQL")]
    API -.->|optional| AI["OpenAI-compatible<br/>model endpoint"]
```

- **iOS app**: SwiftUI, iOS 17 or later, no third-party dependencies. See [`ios/`](ios/README.md).
- **Server**: Python FastAPI with SQLAlchemy and Alembic, on MySQL in Docker. Caddy provides HTTPS in production.
- **AI**: Optional. Intake, Explore and voice input need a model endpoint configured on the server. The rest of the app works without one.

## Getting started

| I want to… | How |
|---|---|
| Use the app | An App Store release is planned. Until then, build it yourself and try the offline demo household. |
| Host it for my own household | Build the app from source and run your own server, with your own AI provider if you want AI. Start with the [Mac quick start](docs/app/mac-quickstart.md), then move to [Production deployment](docs/app/deploy.md) for an always-on server. Personal, noncommercial use only (see [License](#license)). |
| Work on the code | [Mac quick start](docs/app/mac-quickstart.md), [Server configuration](docs/app/setup.md) and [ios/README.md](ios/README.md). |

The App Store version will not connect to self-hosted servers. Self-hosting
means building the iOS app from this repository.

## Documentation

- [Documentation index](docs/app.md): setup, deployment and how each part of the server works
- [Troubleshooting](docs/app/troubleshooting.md)
- [Legacy command-line tool](docs/cli.md) (SQLite, not synced with the app)

## Status

This is a personal project that one family uses every day. Expect rough
edges, and open an issue if something breaks. Code contributions are not
accepted for now (see [CONTRIBUTING.md](CONTRIBUTING.md)).

## License

The source is available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md).
You may use, change and share it for personal and other noncommercial
purposes, such as running it for your own household. Selling it, or using it
in a paid product or service, needs separate permission from the author.

This is not an OSI-approved open source license.

## Credits

Third-party content keeps its own license:

- Recipe library: [HowToCook](https://github.com/Anduin2017/HowToCook) by Anduin2017 and contributors (The Unlicense). The Japanese and English versions are machine translations and have not been reviewed by a person.
- Demo dish photos come from Wikimedia Commons under CC0, CC BY or CC BY-SA. Authors and licences are listed in [ios/CREDITS.md](ios/CREDITS.md).
