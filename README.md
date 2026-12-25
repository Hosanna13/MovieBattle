# MovieBattle

Pick movies you genuinely love, compare them head-to-head, and reveal your personalized top four.

**[Play MovieBattle](https://hosanna13.github.io/MovieBattle/)**

- 617 named entries from the original catalogue.
- Keyless Wikidata movie discovery and search supplement the original films with titles and release years.
- Quick (100), Detailed (200), and Deep (400) comparisons followed by a final forced-choice ranking.
- Profiles and progress are saved locally per browser.

## Catalog and deployment

No account, API token, or developer application is needed. The site automatically fetches additional movies from Wikidata when it has no cached supplemental catalog. Search online and Discover more also work directly from the browser. Movie cards are title-based.

GitHub Pages can serve the repository directly from main. To prebuild a larger catalog and refresh it weekly, choose **GitHub Actions** as the source in [Pages settings](https://github.com/Hosanna13/MovieBattle/settings/pages) and run the **Deploy MovieBattle** workflow once. This is optional for live discovery.

## Local development

Serve with `python3 -m http.server 8000` and open http://localhost:8000. The app reads `original.json` and `api-movies.json` alongside the HTML. Run `node scripts/refresh-catalog.mjs` to generate a static deployment in `dist/` using public Wikidata APIs. If Wikidata is unavailable, the original catalog remains usable.

Sources: [Wikidata](https://www.wikidata.org/).
