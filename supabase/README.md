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
