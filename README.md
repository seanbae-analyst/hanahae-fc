# HANA HAE FC

A mobile-first club app for a recreational football team: attendance votes, tactics videos, fines, club rules and the treasurer's ledger. It installs to the home screen as a PWA.

- Live demo (names anonymized): https://seanbae-analyst.github.io/hanahae-fc/demo.html

## What it does

- **Matches**: add a match and venue, vote in or out, three phone reminders, then a fine for not voting. After the deadline a member sends a reason and an officer approves the change
- **To-dos and polls**: ask members to do something (submit an ID copy, install the app), run a poll or post a notice, with reminders to those who have not answered
- **Line-ups and tactics**: four quarters, drag-and-drop board, scenes from plain Korean text or set situations, exported as a video in the browser, with a record of who watched
- **Fines and discipline**: members report a payment, officers approve it against the bank record
- **Rules**: edit the club rules and the amounts used by the ledger follow
- **Players**: appearances, goals, assists
- **Result images**: match result, record and photo slides (1:1 post or 9:16 story) with the opponent's logo, which is remembered for the next match
- **Ledger**: bank statement upload, this month's unpaid members, dues table with late fees, weekly cash-flow forecast, planned costs. Every edit can be undone

## Files

| File | Role |
|---|---|
| `index.html` | Ledger screens and data. Officers publish it from the app |
| `demo.html` | Same app with anonymized data |
| `club.js`, `club.css` | Club screens |
| `tactic.js` | Tactics engine and video |
| `poster.js` | Match result images |
| `sw.js`, `manifest.webmanifest` | PWA |
| `server/` | Supabase schema, scheduler, push function and tactics-text function |

## Connecting the server

Without a server the app runs in practice mode: data stays on one phone and no phone alerts are sent. To connect a Supabase project:

1. Run `server/schema.sql` in the SQL editor.
2. Set a one-time setup code: `update club.settings set setup_hash = club.h('<your code>') where id = 1;`
3. Deploy `server/push` as an Edge Function named `push` with JWT verification off. It checks its own key.
4. Store its address: `update club.settings set push_url = 'https://<project>.supabase.co/functions/v1/push' where id = 1;`
5. Run `server/cron.sql` once.
6. Put the project URL and the publishable key in `club-config.js`, then publish.
7. In the app, unlock as an officer, open My info and enter the setup code.

Optional, for tactics text the built-in engine does not understand (Gemini free tier, 60 calls a day):

1. Deploy `server/tactic` as an Edge Function named `tactic` with JWT verification off. It checks the officer password itself.
2. Add the secret `GEMINI_API_KEY` in Supabase. Never put the key in this repository or in the app. Player names and phone numbers are removed before a text is sent.
3. `node server/tactic/try.mjs` measures the quality on sample texts with your own key.

`server/test.sql` checks the reminder, fine and approval rules. Run it on a local database, not the live one.
