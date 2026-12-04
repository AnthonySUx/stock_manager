<div align="center">

# Stock Manager

**家にあるもの、今日作るもの、次に買うもの。家族みんなで共有。**

[English](README.md) · 日本語 · [简体中文](README.zh-CN.md)

[Mac で動かす（英語）](docs/app/mac-quickstart.md) · [ドキュメント（英語）](docs/app.md)

</div>

<p align="center">
  <img src="docs/assets/screens/ja-home.webp" width="200" alt="ホーム画面：今日の要対応と献立">
  <img src="docs/assets/screens/ja-inventory.webp" width="200" alt="期限ごとに並んだ在庫一覧">
  <img src="docs/assets/screens/ja-shopping.webp" width="200" alt="補充の目安つきの買い物リスト">
  <img src="docs/assets/screens/ja-explore.webp" width="200" alt="AI に料理を提案してもらう画面">
</p>

Stock Manager は、iPhone・iPad 向けのネイティブアプリと、自分で動かす小さなサーバーでできています。家族グループで一度サインインすれば、全員が同じ在庫、買い物リスト、レシピを見られます。

## できること

- **在庫**：数量、保管場所、持ち主、期限を記録します。期限切れ・期限間近・残りわずかのものが先頭に並びます。
- **AI で入庫**：文章を入力する、話しかける、レシートを撮る。サーバーが下書きにまとめ、確認してまとめて登録します。
- **買い物**：レシピに足りない食材や残りわずかなものがリストに入ります。買ったものにチェックを入れると、そのまま在庫に入ります。
- **レシピ**：[HowToCook](https://github.com/Anduin2017/HowToCook) の家庭料理 約 370 品と、自分のレシピ。家にある食材と足りない食材がひと目で分かります。
- **今日は何を作れる？**：期限が近い食材を使い切れる料理を、家にある調理器具に合わせて提案します。
- **レシピを探す**：食べたいものを伝えると AI が料理を提案します。気に入った案はレシピの下書きとして保存できます。
- **調理モード**：手順ごとの表示と、同時に動かせる複数のタイマー。作り終えると使った食材を在庫から差し引きます。
- **家族**：家族グループのアカウントは一つ。メンバーごとにプロフィールと 4 桁の PIN（任意）を設定できます。今日の献立、リアクション、家族の動きの記録もあります。
- **3 か国語**：日本語・English・简体中文。単位も翻訳され、たとえば「2 斤」は「2斤（1000g）」と表示されます。自分で入力した名前はそのままです。

まず試したいときは、最初の画面でオフラインのデモ家族（佐藤家）を選んでください。

## 仕組み

```mermaid
flowchart LR
    App["iPhone / iPad<br/>SwiftUI"] -->|HTTPS| Caddy
    Caddy --> API["FastAPI"]
    API --> DB[("MySQL")]
    API -.->|任意| AI["OpenAI 互換の<br/>モデル API"]
```

- **iOS アプリ**：SwiftUI、iOS 17 以上、サードパーティ依存なし。[`ios/`](ios/README.md) を参照。
- **サーバー**：Python の FastAPI、SQLAlchemy、Alembic。MySQL は Docker で動かします。本番では Caddy が HTTPS を受け持ちます。
- **AI**：任意です。AI 入庫、レシピを探す、音声入力には、サーバー側でモデル API の設定が必要です。それ以外は AI なしで使えます。

## はじめかた

| やりたいこと | 方法 |
|---|---|
| アプリを使う | App Store で公開する予定です。それまでは自分でビルドして、オフラインのデモ家族を試せます。 |
| 自分の家族用にホストする | アプリをソースからビルドし、自分のサーバーを動かします。AI を使うなら AI プロバイダーも自分で用意します。まず [Mac quick start](docs/app/mac-quickstart.md)、常時運用は [Production deployment](docs/app/deploy.md) へ。個人・非商用の利用に限ります（[ライセンス](#ライセンス)）。 |
| 開発する | [Mac quick start](docs/app/mac-quickstart.md)、[Server configuration](docs/app/setup.md)、[ios/README.md](ios/README.md) |

手順書は英語です。App Store 版は自前のサーバーには接続しません。自分でホストする場合は、このリポジトリから iOS アプリをビルドしてください。

## 状況

ひとつの家族が毎日使っている個人プロジェクトです。不具合があれば issue でお知らせください。今のところコードの寄稿は受け付けていません（[CONTRIBUTING.md](CONTRIBUTING.md)）。

## ライセンス

ソースコードは [PolyForm Noncommercial License 1.0.0](LICENSE.md) で公開しています。自分の家族のために動かすなど、個人・非商用の目的なら使用・改変・共有できます。販売や有料の製品・サービスでの利用には作者の許可が必要です。

OSI 承認のオープンソースライセンスではありません。

## クレジット

第三者のコンテンツはそれぞれのライセンスに従います。

- レシピ：[HowToCook](https://github.com/Anduin2017/HowToCook)（Anduin2017 とコントリビューター、The Unlicense）。日本語版と英語版は機械翻訳で、人によるチェックはまだです。
- デモ用の料理写真は Wikimedia Commons のもの（CC0、CC BY、CC BY-SA）です。作者とライセンスは [ios/CREDITS.md](ios/CREDITS.md) にあります。
