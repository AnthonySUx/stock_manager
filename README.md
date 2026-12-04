<div align="center">

# Stock Manager

**What's for breakfast? Lunch? Dinner? Life's three big questions, answered.**

English · [日本語](README.ja.md) · [简体中文](README.zh-CN.md)

[Website](https://www.mai678.com/) · [Run it on a Mac](docs/app/mac-quickstart.md) · [Docs](docs/app.md)

</div>

<p align="center">
  <img src="docs/assets/screens/en-home.webp" width="200" alt="Home screen with items to handle today and today's menu">
  <img src="docs/assets/screens/en-inventory.webp" width="200" alt="Stock list grouped by expiry">
  <img src="docs/assets/screens/en-shopping.webp" width="200" alt="Shopping list with restock suggestions">
</p>

<p align="center">
  <img src="docs/assets/screens/en-recipes.webp" width="200" alt="Recipe library showing what is in stock">
  <img src="docs/assets/screens/en-explore.webp" width="200" alt="Three AI recipe ideas built from expiring food">
  <img src="docs/assets/screens/en-ai.webp" width="200" alt="AI stock-in list built from a voice note, a receipt and a product photo">
</p>

What you have, what you can cook, what you feel like eating: it's all here. Missing an ingredient? Not sure how to cook it? Want to ask the family? It's taken care of.

Stock Manager is a native iPhone and iPad app. An App Store version is on the way, and you can already run it with your own server. The whole family shares one pantry, one recipe book and one shopping list. Stock, recipe suggestions, shopping and step-by-step cooking, all in one app.

## Why

You open the fridge, and what you wanted for dinner has quietly gone off.<br>
At the shop you have big plans. At the stove your mind goes blank.<br>
You know something is about to expire, but not what to make with it.<br>
The family says "anything is fine". But what is "anything"?

Let the app handle it. Add food in one go, and it remembers the expiry dates. Recipes are suggested from what you have, so you don't wait for the last day to come up with something. AI turns odd cravings into dishes that actually work, and even "anything" gets a suggestion. Want something else? Tell me, and the app will keep growing.

## What it does

- **Pantry**: Remembers quantity, location, owner and expiry date. Items that are expired, expiring soon or running low come first.
- **Shopping list**: Items running low and ingredients a recipe needs are added for you. Back from the shop, tick them off and they go straight into stock.
- **Adding stock**: Fill in the form, or let AI do it (AI can be turned off). Type a sentence, say it out loud, or photograph receipts and the products themselves, and mix them as you like. AI turns it all into one draft, and you confirm the whole batch at once.
- **Recipes**: About 370 home-style dishes from [HowToCook](https://github.com/Anduin2017/HowToCook), plus your own. Each one lists the steps, ingredients and equipment. Add the missing ingredients to the shopping list with one tap.
- **Today's picks**: Recipes suggested from your stock and your kitchen equipment, using up food that expires soon first.
- **Explore**: Say what you feel like for the next meal, with exact conditions or just a vague idea. AI matches existing recipes or creates new ones, which you can edit and save.
- **Cooking mode**: Step-by-step instructions. Several dishes for one meal can share a cooking session, so you prep together and switch between them. Set timers from the recipe and pause them. When you finish, the ingredients used are taken out of stock.
- **Family**: The household shares one set of data. Each member has a profile and can set a 4-digit PIN. Today's menu lets you add dishes and react to each one with Want, Either way or Don't want. For now the menu, reactions and activity feed stay on the device.
- **Three languages**: 简体中文, 日本語 and English. Recipes and units follow the language you choose, so 2 斤 shows as `2 jin (1000 g)` in English. What you type yourself stays as you wrote it.

Want to look around first? On the welcome screen, choose the offline demo household.

## Coming next

- Personal accounts and spaces, creating a household and inviting family
- Today's menu and reactions shared across the family
- A wish list and a weekly meal plan
- Importing recipes from files and screenshots
- Saving dishes you ate out, with AI guessing how to make them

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
- **AI**: Optional, for stock intake and recipes. AI intake, Explore and voice input need a model endpoint configured on the server. The rest of the app works without one.

## Getting started

| I want to… | How |
|---|---|
| Use the app | Coming soon to the App Store. Until then, build it yourself and try the offline demo household. |
| Host it myself | Build the app from source and run it on your own server. For AI features, set up your own AI provider. Start with the [Mac quick start](docs/app/mac-quickstart.md), and see [Production deployment](docs/app/deploy.md) for an always-on server. Personal, noncommercial use only (see [License](#license)). |
| Work on the code | [Mac quick start](docs/app/mac-quickstart.md), [Server configuration](docs/app/setup.md) and [ios/README.md](ios/README.md). |

The App Store version cannot connect to self-hosted servers. To self-host, build the iOS app from this repository.

## License

The source is available under the [PolyForm Noncommercial License 1.0.0](LICENSE.md). You may use, change and share it for personal and other noncommercial purposes, such as running it for your own household. Selling it, or using it in a paid product or service, needs separate permission from the author.

This is not an OSI-approved open source license.

## Credits

Third-party content keeps its own license:

- Recipe library: [HowToCook](https://github.com/Anduin2017/HowToCook) by Anduin2017 and contributors (The Unlicense). The Japanese and English versions are machine translations and have not been reviewed by a person.
- Demo dish photos come from Wikimedia Commons under CC0, CC BY or CC BY-SA. Authors and licences are listed in [ios/CREDITS.md](ios/CREDITS.md).
