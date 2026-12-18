# IMForward

Read your iMessage history from an Android phone or a Chromebook, with the Mac
as a sync client rather than a server.

History stays readable while the laptop is closed, because it lives in a bucket
and not on the Mac. The Mac only pushes new rows while it happens to be awake.

```
 Mac (only when awake)                 always-on, free              Android / Chromebook
┌────────────────────────┐   HTTPS   ┌────────────────────────┐    ┌──────────────────┐
│ IMForward.app          │  ──────►  │ Worker                 │ ─► │ PWA              │
│  • no Dock icon        │  JSONL    │  • HMAC cookie auth    │    │  • installable   │
│  • silent as a daemon  │  chunks   │  • serves app shell    │    │  • offline shell │
│  • reads chat.db ro    │           │  • proxies R2          │    │  • search        │
└────────────────────────┘           └────────────────────────┘    └──────────────────┘
                                              │
                                              ▼
                                    R2: chunks + app shell
```

## Why this shape

The Mac has to be the iMessage endpoint — that is not negotiable, only a
signed-in Mac can read `chat.db`. Everything else follows from not letting it be
the server:

- **History when the lid is closed.** The data has to live somewhere always-on.
  A bucket plus one Worker file is the cheapest thing that qualifies, and needs
  no server to maintain.
- **Silence.** The laptop doubles as a Swift dev box and a computer-use host, so
  the daemon never creates a window, never posts a notification and never takes
  focus. It is launched with a command, and only the no-argument path touches
  SwiftUI at all.
- **No dependencies.** No Node, no wrangler, no Command Line Tools. The app
  talks to the Cloudflare REST API itself and ships its own web shell and Worker
  script inside the bundle.

## Setup

Two halves, and the point is that they can happen on different devices.

**On your phone or laptop — the setup website.** Open the hub, paste a
Cloudflare API token, and it provisions everything: bucket, Worker, secrets,
public address. It hands back a **six-digit code** and your bookmark link.
Create the token at `dash.cloudflare.com/profile/api-tokens` with *Workers
Scripts: Edit*, *Workers R2 Storage: Edit* and *Account Settings: Read* — and
nothing else.

**On your Mac — the app.** Download `IMForward.zip`, unzip, drag to
`/Applications`, open it. Three steps:

1. **Full Disk Access** — add `IMForward.app` in System Settings and turn it on.
   `~/Library/Messages` is TCC-protected and there is no API for this; it is a
   deliberate macOS constraint. The window checks honestly by actually trying to
   open the database, and says so when it works.
2. **Open your messages** — exports and opens the web app at
   `http://127.0.0.1:8465`. Works immediately, no Cloudflare account needed.
3. **Type the six-digit code** — links this Mac to the deployment the website
   just created, publishes the web shell, and shows the bookmark link.

There is a fallback for anyone who would rather not use the hub: a disclosure
group in step 3 takes an API token directly, and the app does the provisioning
itself.

The bookmark link is `https://<name>.<subdomain>.workers.dev/auth?key=<secret>`.
Open it once on each device — phone, Chromebook — and it sets an HttpOnly cookie
for a year. If the link ever leaks, delete `~/.imforward/secrets.json` and set
up again; every existing cookie stops working.

Logs go to `~/Library/Logs/IMForward/log.txt`, and only when something happens.

### Someone else wants to use it

Send them the zip and the hub URL. They set up Cloudflare from their phone, get
a code, type it into the app, and they are running. Each person gets their own
Worker on their own `workers.dev` subdomain, their own bucket and their own
bookmark link. Nothing is shared and nobody pays anything.

## The pairing hub

Cloudflare's API does not send CORS headers, so a browser cannot provision an
account on its own — the token has to go somewhere that will make the calls.
That somewhere is the hub, a Worker you run once.

```
 phone / laptop                      your hub                    their Cloudflare
┌─────────────────┐   token   ┌──────────────┐
│ setup page      │ ────────► │ provision    │ ──────────────► bucket, worker,
│ shows 6-digit   │ ◄──────── │ returns code │                 secrets, domain
│ code            │           └──────┬───────┘
└─────────────────┘                  │ code → url + key
                                     ▼
                          ┌────────────────────┐
                          │ app types the code │
                          └────────────────────┘
```

**The trade-off, plainly:** the hub receives every user's Cloudflare API token.
It is used immediately for the six provisioning calls and then dropped — never
written to KV, never logged. If the hub were ever compromised, anyone who had
used it would have a credential to revoke. That is the cost of moving setup off
the Mac, and it is why the setup page insists on a narrowly scoped token.

Codes are six digits, live five minutes, and die on first use. Guessing is
further slowed by a per-IP attempt counter, though KV is eventually consistent,
so treat that as a speed bump rather than a wall.

Deploy it once:

```bash
cd hub
npx wrangler kv namespace create PAIRS    # put the id in wrangler.toml
./build.sh
```

`build.sh` copies the Worker script in as text and deploys. Then set the hub's
URL in `mac/Sources/IMForwardCore/Hub.swift` before building the app, and set
`DOWNLOAD_URL` on the hub Worker so the page can offer the installer.

## Layout

```
mac/
  Sources/IMForwardCore/   reader, decoder, exporter, Cloudflare client, pairing
  Sources/imforward/       CLI dispatcher + SwiftUI setup window
  Tests/                   decoder tests
  build.sh                 assemble IMForward.app for local use
  release.sh               universal build, sign, notarize, staple
  fixtures/make-fixture.sh synthetic chat.db for offline development
web/                       PWA shell, bundled into the app and published to R2
worker/index.js            Worker, installed by the hub and bundled in the app
hub/                       pairing hub: setup page + code redemption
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
`X-IMForward-Key` header, and the Worker writes them to R2. Going through the
Worker rather than to R2 directly is what keeps the credential count at one: no
Cloudflare account id, no R2 API token, no request signing. A local
`.uploaded.json` cache records size and mtime, so a sync that found nothing new
sends zero requests.

The web shell is served from the same bucket as the data, so the Worker is a
single script with one binding — which is what makes it deployable with one API
call instead of an asset manifest.

**Not handled yet:** deletions and edits. Append-only sync cannot see them, so
an unsent message stays visible. Fixing it needs a periodic reconciliation sweep
that compares `ROWID` sets per chat.

## Building

Day to day:

```bash
cd mac && ./build.sh
```

That assembles `build/IMForward.app` and signs it with whatever identity is in
the keychain. Signing matters: Full Disk Access is bound to the code-signing
identity, so an ad-hoc signature silently drops the grant on every rebuild.

To produce a distributable, notarized build:

```bash
xcrun notarytool store-credentials imforward   # once
KEYCHAIN_PROFILE=imforward ./release.sh
```

`release.sh` builds arm64 and x86_64, signs with hardened runtime, notarizes,
staples, and writes `build/IMForward.zip`. It needs a `Developer ID Application`
identity, which is the one thing here that costs money.

Preview locally without touching Cloudflare:

```bash
mac/build/IMForward.app/Contents/MacOS/imforward export --output /tmp/imf-out
mac/build/IMForward.app/Contents/MacOS/imforward serve --output /tmp/imf-out --web web --port 8080
```

Bound to `127.0.0.1` only.

## Sending

Deliberately out of scope for v1. It is a clean seam — an `outbox` object in the
Worker, a poller on the Mac, and a send path behind one protocol — so nothing
here needs rewriting for it. The hard part is not the transport, it is that
sending on macOS means driving Messages.app or its private frameworks, and both
of those can steal focus. Worth proving `open -gj -a Messages` stays quiet
before building on it.

## Risks

- **macOS 27 schema is unverified.** The reader introspects columns at runtime
  and falls back by name rather than assuming a version, and `imforward probe`
  dumps what it actually found. If your `chat.db` turns out to be shaped
  differently, that output is the place to start.
- **`attributedBody` decoding** is the fiddliest part of the reader and the most
  likely thing to break on a future macOS. The decoder walks the decoded object
  graph rather than parsing the archive by hand, which covers array-of-runs and
  bare-dictionary roots as well as a plain `NSAttributedString`.
- **844 MB database.** Text-only export is a small fraction of that, and R2's
  free tier is 10 GB. Attachments are not exported and would blow past it.
- **Real-time only while the Mac is awake.** New messages appear when the Mac
  next syncs. Nothing can push from a sleeping laptop.
- **The Cloudflare deploy path is untested against a live account.** The request
  shapes follow the documented API, but I could not run them without a token.
  `imforward export` and the local server are exercised; the API calls are not.
