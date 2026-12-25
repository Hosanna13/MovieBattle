# MovieBattle release plan

## v29 preview on the development branch

- Offer three tournament sizes. Short has 48 movies (3 × 16), Classic has 64 (4 × 16), and Extended has 128 (8 × 16). Custom supports 3, 4, 8 or 16 groups with 15–20 movies each. Keep older saves playable.
- Compare size cards with a guided two-step setup. Ask first-time players to start a game and explain what happens after each group. Prefer the version they can use without coaching.
- Open How to play from the header or setup. Slide it up from the bottom with a large ×, support Escape, respect reduced motion, and let players try a practice choice without saving it.
- Move source links off the cards into Movie credits. Keep poster, title, year and Haven’t seen visible. Keep technical explanations out of the setup and results.
- Restore a valid Supabase session on return to the same browser. Keep recovery sessions temporary. Keep cloud saves separate from local profiles.
- Include group playoff picks in displayed wins, losses, games, points and points per game. Mark the qualifier. Compute qualifying seeds from preliminary games only. Rebuild the display from saved choices after Undo.

## v29 remaining gameplay work

- Add one Film info button for both movies in the current matchup. Show each title, release year when available, and a brief spoiler-free summary of both films side by side (decide the exact layout later). Opening and closing the info view must leave the matchup and scores unchanged.
- Use the film summary as a fallback when a movie's poster/artwork does not show up: show a readable title and available summary on the affected card. If the summary is missing too, keep the title and known year, with the usual voting and Haven’t seen controls. Never count a failed image as a skip or a loss. Test one or both posters missing, unavailable summaries, and slow connections.
- Replace unfamiliar movies in place, including both at once. Allow repeated skips without pop-ups. Preserve group sizes and filters. Exclude duplicates, previous groups and skipped films. Repair affected scores and schedule missing comparisons. If the pool runs out, offer to save and exit or adjust the pool without silently shrinking the draw.
- Verify equal opportunities, fair group playoffs, tie handling and randomized bracket order. Revisit whether two initial comparisons produce good results without making games too long.
- Keep the champion, then compare movies that lost directly to that champion in the playoffs to determine the runner-up. With consistent preferences this finds second among playoff entrants. It cannot recover a favorite eliminated within a group. Decide separately whether to extend placement matches to the top four.
- Restart a regular tournament with the same lineup or a new draw using the same settings. Support All-Stars restarts using eligible champions. Confirm first, preserve completed history and prevent duplicate seasons or awards. Sync signed-in changes.
- Audit repeated Undo across replacements, tiebreakers, reveals, playoffs, final results and All-Stars. Restore the exact matchup, standings, progress, eligibility, bracket, and awards together.

## Before release

- Verify sign-up, login, refresh, browser restart, explicit logout, password changes and recovery, expired sessions, shared devices and multiple tabs. Check that guest migration preserves the local backup and never overwrites an existing cloud save.
- Test offline retries, concurrent devices, interrupted tournaments, returning players, Hall of Fame, exports and All-Stars.
- Check small phones, tablets, desktop, large text, contrast, keyboard focus, screen readers, reduced motion and touch targets. Test with older first-time players.
- Run the unit and browser suites. Verify live authentication with a test account. Resolve critical issues and review changes before merging to main.

## V2 · Know Your Friends

Keep traditional tournaments first, with optional social play below. Support username search, requests, accept or decline, friend management and invitations.

1. Generate the same five distinct movies for all invited friends. Decide how to select them and handle unfamiliar candidates before locking predictions.
2. Allow one private pick per friend. Lock at tournament start and include all five in the draw. Keep guesses hidden through play.
3. Reveal results after completion. Verify the result server-side, award one point per correct friend exactly once, and record streaks. No deductions. Decide how to treat restarts, abandoned games and a champion outside the five.
4. Show only prediction points, best streak and Friends Who Know You Best. Omit accuracy, attempt totals, missed predictions and losing streaks.
5. Notify players about requests, invitations and results. Enforce friend-only visibility and prevent clients from writing scores directly.

## Development tools

Use Google AI Studio for alternative layouts and test ideas. Keep real player records and secrets out of prompts. Work on a development branch, review changes in GitHub and keep production deployment separate. No paid Gemini API or new hosting is required for this plan.
