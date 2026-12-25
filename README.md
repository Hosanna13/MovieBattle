# MovieBattle

Pick movies you genuinely love, compare them head-to-head, and reveal your personalized top four.

**[Play MovieBattle](https://hosanna13.github.io/MovieBattle/)**

- 617 named entries from the original 620-ish movie catalogue; five shorthand duplicates or descriptive notes were excluded.
- A separate starter catalog and additional TMDB movies supplement the original films.
- Quick (100), Detailed (200), or Deep (400) comparisons, followed by an exact forced-choice ranking of the shortlisted contenders.
- Profiles and progress are saved locally per browser. No login or shared backend.

## Enable TMDB and automatic deployment

1. Get your TMDB API **Read Access Token** at https://www.themoviedb.org/settings/api.
2. At [repository Actions secrets](https://github.com/Hosanna13/MovieBattle/settings/secrets/actions), add a repository secret named `TMDB_TOKEN`. Never put the token in source code.
3. At [GitHub Pages settings](https://github.com/Hosanna13/MovieBattle/settings/pages), set **Source** to **GitHub Actions**.
4. Under [Actions](https://github.com/Hosanna13/MovieBattle/actions), run **Deploy MovieBattle with TMDB** using the **Run workflow** button.

The workflow automatically deploys on main updates and refreshes its movie snapshot weekly. It also attempts to match original titles to their posters without changing the original IDs; uncertain matches remain as title cards. Without the secret, the build deploys the original catalog with online Wikidata search.

## Local development

Serve the repository with `python3 -m http.server 8000`, and visit http://localhost:8000. The website is a standalone HTML document and reads `original.json` and `api-movies.json` from the same directory.

Run `node scripts/refresh-catalog.mjs` to generate a production build in `dist/`; set `TMDB_TOKEN` in your shell to populate the supplemental API catalog.
