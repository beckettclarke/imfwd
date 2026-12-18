# IMForward

Read your iMessage history from an Android phone or a Chromebook, with the Mac
as a sync client rather than a server.

The frontend is a static site at **imfwd.beckettclarke.ca**. You sign in with a
username and password, and it reads your archive out of your own Cloudflare
account. History stays readable while the laptop is closed, because it lives in
a bucket and not on the Mac.

```
   imfwd.beckettclarke.ca            imforward-hub (yours)        imforward.<you>.workers.dev
  ┌──────────────────┐   login   ┌──────────────────┐         ┌──────────────────────┐
  │ sign in          │ ────────► │ username →       │ ──────► │ serves chunks from  │
  │ chat list        │           │ worker URL       │         │ R2, CORS-enabled    │
  │ thread view      │ ◄──────── └──────────────────┘         └──────────┬───────────┘
  └──────────────────┘   url                                 PUT /upload/ │
                                                                 ▲
                                                        ┌─────────┴──────────┐
                                                        │ IMForward.app (Mac) │
                                                        │ reads chat.db,      │
                                                        │ pushes new chunks   │
                                                        └────────────────────┘
```

## Why sign in with a password

Each person's archive lives behind their own Worker, guarded by a secret key.
That key is derived from the password in the browser:

```
key = PBKDF2-SHA256(password, salt=username, iterations=310000)
```

The key becomes the Worker's `IMFORWARD_SECRET`. The hub stores only
`sha256(key)` — enough to check a login, never enough to read a message.

Three consequences worth knowing:

- **The hub cannot read your messages.** It has no key, only a hash.
- **Forget your password and you must set up again.** Your messages are still in
  the bucket; you just get a new secret. There is no reset.
- **A weak password is a weak archive.** Anyone who guesses it derives the same
  key. Use a long one.

## Setup

**On any device — the setup page.** Open
`https://imforward-hub.beckett-clarke.workers.dev`, paste a Cloudflare API token
(*Workers Scripts: Edit*, *Workers R2 Storage: Edit*, *Account Settings: Read*
— nothing else), pick a username and password, and it provisions your account.
It ends by showing a six-digit code.

**On your Mac — the app.** Unzip `IMForward.zip`, drag to `/Applications`, open
it. Four steps:

1. **Full Disk Access** — add `IMForward.app` in System Settings. There is no
   API for this; it is a deliberate macOS constraint. The window checks honestly
   by actually opening `chat.db`.
2. **Open your messages** — exports and opens `http://127.0.0.1:8465`. Works
   immediately, with no account at all.
3. **Type the six-digit code** — links this Mac to the deployment the setup page
   created.
4. **Turn on background sync** — installs a LaunchAgent that runs at login and
   restarts on crash.

Then sign in at **imfwd.beckettclarke.ca** from any device.

### Contact names and photos

Turn on **Sync contact names and photos** in the Mac app and allow Contacts
access. This is optional. IMForward matches message addresses to contacts on
your Mac and includes only matching names and JPEG thumbnails up to 96 pixels
in your archive. You can still search by phone number or email.

The background agent checks contacts every five minutes. Choose **Open my
messages** to update the local copy now. Turn the switch off to clear the
contact file on the next export and upload. Refresh the reader to see changes.
Existing Workers serve `chats/contacts.json` under the same access rules as
message history.

Logs go to `~/Library/Logs/IMForward/log.txt`, and only when something happens.

### Someone else wants to use it

Send them the zip and the setup URL. They pick their own username and password,
get their own Worker and bucket, and sign in at the same frontend. Nothing is
shared and nobody pays anything.

## Layout

```
docs/          the frontend — published to imfwd.beckettclarke.ca
hub/           pairing hub: setup page, sign-in directory, code redemption
worker/        the per-user Worker, installed by the hub into each account
mac/           the Mac app: reader, exporter, uploader, setup window
```

`hub/` and `worker/` are yours to run once; `docs/` is the only part visitors
see.

## Deploying

The hub, after changing `hub/` or `worker/`:

```bash
cd hub && ./build.sh     # copies worker/index.js in as text, then wrangler deploy
```

The frontend publishes from the `live` branch, which is a deliberate gate:

```bash
ship site
```

## How the sync works

Each chat becomes `chats/<chat id>/000001.jsonl`, holding up to 500 messages.
A run asks the database only for rows newer than that chat's cursor, so waking
the Mac after a week costs one small query per active chat instead of a full
scan. Chunks are immutable once written — a new message appends to the last
chunk until it fills, then starts a new one.

A corrupt `index.json` is a hard error rather than a fresh start, because
starting over would append duplicates to chunks already on disk.

The daemon pushes changed files to `<worker>/upload/<key>` with an
`X-IMForward-Key` header. A local `.uploaded.json` cache records size and mtime,
so a sync that found nothing new sends zero requests.

**Not handled yet:** deletions and edits. Append-only sync cannot see them, so
an unsent message stays visible. Fixing it needs a periodic reconciliation sweep
that compares `ROWID` sets per chat.

## Risks

- **macOS 27 schema is unverified.** The reader introspects columns at runtime
  and falls back by name rather than assuming a version. `imforward probe` dumps
  what it actually found.
- **`attributedBody` decoding** is the fiddliest part of the reader. The decoder
  walks the decoded object graph rather than parsing the archive by hand.
- **844 MB database.** Text-only export is a small fraction; R2's free tier is
  10 GB. Attachments are not exported.
- **Real-time only while the Mac is awake.** New messages appear when the Mac
  next syncs.
- **The hub is a login service you operate.** A compromise exposes usernames and
  password hashes, not credentials. Rate limiting on login is best-effort,
  because KV is eventually consistent.
- **The Cloudflare provisioning calls are untested against a live account.**
  They follow the documented API; the setup page surfaces any error verbatim.
