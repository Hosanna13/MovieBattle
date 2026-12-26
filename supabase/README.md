# MovieBattle accounts

Apply migrations in numeric order to a dedicated MovieBattle project. The username trigger requires a username on every new account. Keep email confirmation on. Deploy moviebattle-login with legacy JWT verification disabled for that function only. It handles pre-login requests, checks credentials through Supabase Auth, and reads administrative credentials only from the server environment.

## Email delivery

Configure a verified sender in Authentication → Emails → SMTP Settings. Store SMTP credentials only in the dashboard. Set the Site URL to the deployed application. Keep the signup confirmation link and set the Reset password template to the following HTML.

```html
<h2>Reset your MovieBattle password</h2>
<p>Enter this one-time code in MovieBattle to choose a new password.</p>
<p><strong>{{ .Token }}</strong></p>
<p>If you didn't request this code, ignore this email. Never share this code.</p>
```

Use an external test mailbox to verify confirmation, username and email login, incorrect and expired recovery codes, successful reset, old password rejection and code reuse rejection. Verify player isolation with a second account and save conflicts in two tabs. Account sessions stay in memory and require login after reload. Guest and named local profiles remain in browser storage.

## Know Your Friends (V2)

Apply `supabase/migrations/003_know_your_friends.sql` after `001_player_state.sql` and `002_usernames.sql` to enable signed-in friend search, requests, private 5-movie predictions, server-verified scoring, streaks, and notifications. Direct table writes are revoked; all actions execute through `security definer` RPCs.

## Automated checks

Run `node --test player-store.test.mjs cloud-sync.test.mjs tournament.test.mjs friends.test.mjs`. With Playwright and Chromium installed, run `node tests/accounts.cjs` from the repository root. The mobile smoke test mocks the Supabase SDK and network responses. It does not send mail or verify live service configuration.

## Anonymous tournament statistics

Apply `supabase/migrations/007_anonymous_gameplay_stats.sql` after the earlier migrations. No extra service or API key is required. Players must enable **Share anonymous gameplay statistics** in Settings before starting a new tournament. The client sends a start event and the first terminal event (completion or explicit abandonment); Save & exit is not abandonment. Browser opt-out stops future collection and clears unsent events. An event already sent cannot be withdrawn individually because no player ID is stored. No user, device, film, vote, or session identifiers are sent; independent random receipt IDs support retry deduplication. Service infrastructure may retain standard network logs. Receipts are cleaned up after 30 days on subsequent submissions, and aggregate totals are retained. Do not interpret these opt-in, client-reported metrics as audited data; abandoned tabs, retries, and opt-outs may skew them.

Only the database administrator can read the aggregates. In the Supabase SQL Editor:

```sql
select day, started, completed, abandoned,
  round(100.0 * initial_returning / nullif(initial_films,0),2) as repeat_pct,
  round(comparisons::numeric / nullif(completed+abandoned,0),1) as avg_decisions_per_ended_game,
  unseen_actions, unseen_films, replacements,
  round(100.0 * undersized_groups / nullif(terminal_groups,0),2) as undersized_group_pct
from public.gameplay_daily_stats
order by day desc;
```

The day represents receipt time in UTC, not the original play date. Completion and starts can fall on different days. For completed-vs-abandoned rate, divide completed by completed + abandoned across a sufficiently long date range. Public submission is best-effort and is not an authenticated analytics source; never use this metric to award points or enforce permissions.

Run `node tests/gameplay-stats-sql.mjs` after installing dev dependencies to verify database validation, duplicate receipt handling, and restricted table access.
