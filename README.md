# MovieBattle

**[Play MovieBattle](https://hosanna13.github.io/MovieBattle/)**

A head-to-head movie ranking game with 645 starting movies. The full catalog is automatically entered; no upfront selection or mode picker.

## How to play

- Choose which of two films you prefer. Every known film is inserted into your personal ranking using binary insertion sorting, with no Elo or initial scoring stage.
- Use **Haven't seen** to keep unfamiliar films out of the ranking, **Undo** to reverse the last decision, and **End / view ranking** to review the placed movies whenever you want.
- Review the live leaders, wins, losses, win rate, and current rank. Win rate is descriptive only; placement is determined by forced choices.
- The starting round is complete after all films have been placed or skipped. Add extra online films and resume at any point. A full 645-film run may take roughly 5,000 comparisons.
- Each new profile saves progress locally. Export results as JSON.

## Online movies and artwork

Wikidata supplements the starting catalog without an API key or account. Up to 24 unique API movies are added to a new session when available, and optional extra batches add up to 30 films. The app requests available Commons film posters, logos, or related images for visible contenders, displays credits, and uses a title card when a suitable freely licensed image cannot be found. Online services may be temporarily unavailable.

## Deployment

GitHub Pages can serve the repository directly from main. To prebuild the supplemental catalog weekly, choose **GitHub Actions** in [Pages settings](https://github.com/Hosanna13/MovieBattle/settings/pages) and run **Deploy MovieBattle**. No secret is required.

Serve locally with `python3 -m http.server 8000`. Run `node scripts/refresh-catalog.mjs` to generate the production build in `dist/`.

Sources: [Wikidata](https://www.wikidata.org/) and [Wikimedia Commons](https://commons.wikimedia.org/).


## Know Your Friends scoring update

Apply Supabase migrations in order, including `supabase/migrations/006_kyf_final_four_scoring.sql`. New friend games award +1 per selected movie reaching the main-bracket semifinals, and +1 for correctly predicting the overall champion (maximum 5). Existing sessions keep their original rules. The client pauses new-game creation until the migration is available.

Run `npm test` for the JavaScript suite, and `npm run test:sql` after `npm install` for a disposable local PostgreSQL scoring integration test. The SQL test does not connect to Supabase.

## Design checks

Impeccable is configured for this project; `PRODUCT.md` captures the confirmed product direction. In your local Codex checkout, install the project skill and enable its checks:

```sh
npx impeccable install --providers=codex --scope=project --yes
npx impeccable hooks on
npx impeccable doctor --json
```

Trust the project hooks in Codex Settings if prompted. Preserve the current visual identity in narrow UI changes.
