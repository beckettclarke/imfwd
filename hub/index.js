import workerScript from './worker-script.txt';

const CODE_TTL_SECONDS = 300;
const ATTEMPT_WINDOW_SECONDS = 60;
const MAX_ATTEMPTS_PER_MINUTE = 20;

const SCRIPT_NAME = 'imforward';
const BUCKET_NAME = 'imforward';

/**
 * The pairing hub and login directory.
 *
 * Worth being precise about what it holds:
 *
 *  - Setup takes a Cloudflare token, a username and a key the browser derived
 *    from a password. It provisions the account and stores only sha256(key).
 *    The key itself becomes that Worker's read secret and is never written here.
 *  - Login takes a username and the same derived key, hashes it and compares.
 *    On a match it returns the user's Worker URL. It cannot hand back the key,
 *    because it does not have it.
 *
 * So a compromise exposes usernames and password hashes, not credentials. Weak
 * passwords are still crackable from the hashes, which is why setup asks for a
 * long one.
 */
export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') return preflight(env);

    if (request.method === 'GET' && (url.pathname === '/' || url.pathname === '/index.html')) {
      return new Response(PAGE(env), {
        headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' },
      });
    }

    if (url.pathname === '/api/setup' && request.method === 'POST') return setup(request, env);
    if (url.pathname === '/api/login' && request.method === 'POST') return login(request, env);
    if (url.pathname === '/api/redeem' && request.method === 'POST') return redeem(request, env);

    return fail(env, 'not found', 404);
  },
};

async function setup(request, env) {
  if (!(await allow(env, ip(request)))) return fail(env, 'Too many attempts. Wait a minute.', 429);

  const body = await readJSON(request);
  if (!body) return fail(env, 'Expected a JSON body.', 400);

  const token = String(body.token ?? '').trim();
  const username = normalize(body.username);
  const key = String(body.key ?? '').trim();

  if (!token) return fail(env, 'Paste an API token first.', 400);
  if (!username) return fail(env, 'Pick a username.', 400);
  if (!/^[a-z0-9][a-z0-9-]{2,31}$/.test(username)) {
    return fail(env, 'Usernames are 3-32 characters: lowercase letters, digits and dashes.', 400);
  }
  if (!/^[0-9a-f]{64}$/.test(key)) return fail(env, 'Choose a password of at least 8 characters.', 400);

  if (await env.PAIRS.get(`user:${username}`)) return fail(env, 'That username is taken.', 409);

  const cf = new Cloudflare(token);

  let account;
  try {
    account = await cf.firstAccount();
  } catch (error) {
    return fail(env, `Cloudflare rejected that token: ${error.message}`, 400);
  }

  try {
    await cf.ensureBucket(account.id, BUCKET_NAME);
    await cf.deployScript(account.id, SCRIPT_NAME, workerScript, env.PAGES_ORIGIN);

    const uploadKey = randomHex(32);
    await cf.putSecret(account.id, SCRIPT_NAME, 'IMFORWARD_SECRET', key);
    await cf.putSecret(account.id, SCRIPT_NAME, 'IMFORWARD_UPLOAD_KEY', uploadKey);

    const subdomain = await cf.ensureSubdomain(account.id);
    await cf.enableSubdomain(account.id, SCRIPT_NAME);

    const workerUrl = `https://${SCRIPT_NAME}.${subdomain}.workers.dev`;
    const code = await storePairing(env, { workerUrl, uploadKey });

    await env.PAIRS.put(`user:${username}`, JSON.stringify({
      workerUrl,
      keyHash: await sha256Hex(key),
    }));

    return json({ code, username, workerUrl, signInUrl: env.PAGES_URL ?? '' }, env);
  } catch (error) {
    return fail(env, `Cloudflare rejected the setup: ${error.message}`, 502);
  }
}

async function login(request, env) {
  if (!(await allow(env, ip(request)))) return fail(env, 'Too many attempts. Wait a minute.', 429);

  const body = await readJSON(request);
  if (!body) return fail(env, 'Expected a JSON body.', 400);

  const username = normalize(body.username);
  const key = String(body.key ?? '').trim();
  if (!username || !key) return fail(env, 'Enter your username and password.', 400);

  const record = await env.PAIRS.get(`user:${username}`, 'json');
  if (!record?.keyHash) return fail(env, 'Wrong username or password.', 401);

  if (!equal(await sha256Hex(key), record.keyHash)) {
    return fail(env, 'Wrong username or password.', 401);
  }

  return json({ username, workerUrl: record.workerUrl }, env);
}

async function redeem(request, env) {
  if (!(await allow(env, ip(request)))) return fail(env, 'Too many attempts. Wait a minute.', 429);

  const body = await readJSON(request);
  if (!body) return fail(env, 'Expected a JSON body.', 400);

  const code = String(body.code ?? '').replace(/\D/g, '');
  if (code.length !== 6) return fail(env, 'Enter the six-digit code.', 400);

  const key = `pair:${code}`;
  const pairing = await env.PAIRS.get(key, 'json');
  if (!pairing) return fail(env, 'That code has expired or was already used.', 404);

  await env.PAIRS.delete(key);
  return json(pairing, env);
}

async function storePairing(env, value) {
  for (let attempt = 0; attempt < 8; attempt += 1) {
    const code = String(Math.floor(Math.random() * 1_000_000)).padStart(6, '0');
    if (await env.PAIRS.get(`pair:${code}`)) continue;

    await env.PAIRS.put(`pair:${code}`, JSON.stringify(value), { expirationTtl: CODE_TTL_SECONDS });
    return code;
  }
  throw new Error('could not allocate a pairing code');
}

/**
 * Best-effort brake on guessing. KV is eventually consistent, so treat it as a
 * speed bump rather than a wall — the real protections are a long password and
 * the fact that the hub never holds the key.
 */
async function allow(env, address) {
  if (!env.PAIRS) return true;

  const key = `try:${address}`;
  const count = Number(await env.PAIRS.get(key) ?? 0);
  if (count >= MAX_ATTEMPTS_PER_MINUTE) return false;

  await env.PAIRS.put(key, String(count + 1), { expirationTtl: ATTEMPT_WINDOW_SECONDS });
  return true;
}

function preflight(env) {
  return new Response(null, {
    status: 204,
    headers: {
      'access-control-allow-origin': env.PAGES_ORIGIN ?? '',
      'access-control-allow-methods': 'POST, GET, OPTIONS',
      'access-control-allow-headers': 'content-type',
      'access-control-max-age': '86400',
    },
  });
}

function fail(env, message, status) {
  return json({ error: message }, env, status);
}

function json(value, env, status = 200) {
  const headers = {
    'content-type': 'application/json; charset=utf-8',
    'cache-control': 'no-store',
    vary: 'Origin',
  };
  if (env.PAGES_ORIGIN) headers['access-control-allow-origin'] = env.PAGES_ORIGIN;

  return new Response(JSON.stringify(value), { status, headers });
}

function normalize(value) {
  return String(value ?? '').trim().toLowerCase();
}

function ip(request) {
  return request.headers.get('cf-connecting-ip') ?? 'unknown';
}

async function readJSON(request) {
  try {
    return await request.json();
  } catch {
    return null;
  }
}

function randomHex(bytes) {
  const buffer = new Uint8Array(bytes);
  crypto.getRandomValues(buffer);
  return [...buffer].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

async function sha256Hex(text) {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

function equal(a, b) {
  if (a.length !== b.length) return false;
  let difference = 0;
  for (let i = 0; i < a.length; i += 1) difference |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return difference === 0;
}

class Cloudflare {
  constructor(token) {
    this.token = token;
    this.base = 'https://api.cloudflare.com/client/v4';
  }

  async firstAccount() {
    const body = await this.call('GET', '/accounts');
    const account = body.result?.[0];
    if (!account?.id) throw new Error('this token has no account');
    return account;
  }

  async ensureBucket(accountID, name) {
    try {
      await this.call('POST', `/accounts/${accountID}/r2/buckets`, { name });
    } catch (error) {
      if (error.status !== 409) throw error;
    }
  }

  async deployScript(accountID, name, script, pagesOrigin) {
    const boundary = `imforward-${Math.random().toString(36).slice(2)}`;
    const metadata = JSON.stringify({
      main_module: 'index.js',
      compatibility_date: '2025-01-01',
      bindings: [{ type: 'r2_bucket', name: 'BUCKET', bucket_name: BUCKET_NAME }],
      // The frontend lives on GitHub Pages, so this Worker must accept reads
      // from that origin.
      ...(pagesOrigin ? { vars: { PAGES_ORIGIN: pagesOrigin } } : {}),
    });

    const parts = [
      `--${boundary}\r\n`,
      'Content-Disposition: form-data; name="metadata"\r\n',
      'Content-Type: application/json\r\n\r\n',
      metadata,
      '\r\n',
      `--${boundary}\r\n`,
      'Content-Disposition: form-data; name="index.js"; filename="index.js"\r\n',
      'Content-Type: application/javascript+module\r\n\r\n',
      script,
      `\r\n--${boundary}--\r\n`,
    ].join('');

    await this.call('PUT', `/accounts/${accountID}/workers/scripts/${name}`, parts, {
      'content-type': `multipart/form-data; boundary=${boundary}`,
    });
  }

  async putSecret(accountID, name, secretName, value) {
    await this.call('PUT', `/accounts/${accountID}/workers/scripts/${name}/secrets`, {
      name: secretName,
      text: value,
      type: 'secret_text',
    });
  }

  async ensureSubdomain(accountID) {
    const existing = await this.call('GET', `/accounts/${accountID}/workers/subdomain`);
    if (existing.result?.subdomain) return existing.result.subdomain;

    const name = `imforward-${Date.now().toString(36)}`;
    const created = await this.call('PUT', `/accounts/${accountID}/workers/subdomain`, { subdomain: name });
    return created.result?.subdomain ?? name;
  }

  async enableSubdomain(accountID, name) {
    await this.call('POST', `/accounts/${accountID}/workers/scripts/${name}/subdomain`, {
      enabled: true,
      previews_enabled: false,
    });
  }

  async call(method, path, body, extraHeaders = {}) {
    const response = await fetch(`${this.base}${path}`, {
      method,
      headers: {
        authorization: `Bearer ${this.token}`,
        ...(body ? { 'content-type': 'application/json' } : {}),
        ...extraHeaders,
      },
      body: body ? (typeof body === 'string' ? body : JSON.stringify(body)) : undefined,
    });

    let payload = null;
    try {
      payload = await response.json();
    } catch {
      // Non-JSON error bodies are reported with the status alone.
    }

    if (!response.ok || payload?.success === false) {
      const message = payload?.errors?.[0]?.message ?? `HTTP ${response.status}`;
      const error = new Error(message);
      error.status = response.status;
      throw error;
    }

    return payload;
  }
}

function PAGE(env) {
  const pages = env.PAGES_URL ?? '';
  const download = env.DOWNLOAD_URL ?? '';

  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Set up IMForward</title>
<style>
  :root {
    color-scheme: dark;
    --bg: #0f1115; --card: #161a21; --text: #e6e9ef; --muted: #8b93a1;
    --accent: #4c8dff; --border: #262c36; --danger: #ff6b6b;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; min-height: 100vh; display: grid; place-items: center; padding: 24px;
    background: var(--bg); color: var(--text);
    font: 15px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    -webkit-font-smoothing: antialiased;
  }
  main { width: 100%; max-width: 460px; background: var(--card);
    border: 1px solid var(--border); border-radius: 14px; padding: 28px; }
  h1 { margin: 0 0 6px; font-size: 20px; letter-spacing: -0.01em; }
  h2 { font-size: 16px; margin: 0 0 4px; }
  .lede { margin: 0 0 22px; color: var(--muted); font-size: 14px; }
  label { display: block; margin: 0 0 6px; font-size: 13px; color: var(--muted); }
  input, textarea {
    width: 100%; padding: 10px 12px; margin-bottom: 14px;
    border: 1px solid var(--border); border-radius: 8px;
    background: var(--bg); color: var(--text); font: inherit;
  }
  textarea { min-height: 72px; resize: vertical;
    font: 13px/1.4 ui-monospace, SFMono-Regular, Menlo, monospace; }
  input:focus, textarea:focus { outline: 2px solid var(--accent); outline-offset: -1px; }
  button { width: 100%; margin-top: 4px; padding: 11px 14px; border: 0;
    border-radius: 8px; background: var(--accent); color: #fff;
    font: inherit; font-weight: 600; cursor: pointer; }
  button:disabled { opacity: .5; cursor: default; }
  a { color: var(--accent); }
  .hint { margin: 8px 0 0; font-size: 13px; color: var(--muted); }
  .error { margin-top: 14px; color: var(--danger); font-size: 14px; }
  .result { margin-top: 24px; padding-top: 20px; border-top: 1px solid var(--border); }
  .code { font: 700 34px/1 ui-monospace, SFMono-Regular, Menlo, monospace;
    letter-spacing: .18em; margin: 4px 0 14px; }
  .row { display: flex; gap: 10px; }
  .row > div { flex: 1; }
  [hidden] { display: none !important; }
</style>
</head>
<body>
<main>
  <h1>Set up IMForward</h1>
  <p class="lede">Creates your storage and your sign-in. Takes about a minute.</p>

  <form id="setup">
    <label for="token">Cloudflare API token</label>
    <textarea id="token" spellcheck="false" autocomplete="off"
      placeholder="Paste your token here"></textarea>
    <p class="hint">Create one at
      <a href="https://dash.cloudflare.com/profile/api-tokens" target="_blank" rel="noreferrer">dash.cloudflare.com/profile/api-tokens</a>
      with <strong>Workers Scripts: Edit</strong>, <strong>Workers R2 Storage: Edit</strong>
      and <strong>Account Settings: Read</strong>. Nothing else.</p>

    <div class="row">
      <div>
        <label for="username">Username</label>
        <input id="username" autocomplete="username" placeholder="alex">
      </div>
      <div>
        <label for="password">Password</label>
        <input id="password" type="password" autocomplete="new-password" placeholder="long and unique">
      </div>
    </div>
    <p class="hint">Your password never leaves this page. It becomes a key here in your
      browser, and only a hash of that key is stored.</p>

    <button id="submit" type="submit">Set up</button>
    <p class="error" id="error" hidden></p>
  </form>

  <section class="result" id="done" hidden>
    <h2>Your code</h2>
    <p class="lede" style="margin-bottom:0;">Type this into IMForward on your Mac.</p>
    <div class="code" id="code">······</div>
    ${pages ? `<p class="hint">Then sign in at <a href="${pages}">${pages.replace('https://', '').replace('http://', '')}</a>.</p>` : ''}
    ${download ? `<p class="hint"><a href="${download}">Download IMForward for Mac</a></p>` : ''}
  </section>
</main>

<script>
  const form = document.getElementById('setup');
  const token = document.getElementById('token');
  const username = document.getElementById('username');
  const password = document.getElementById('password');
  const submit = document.getElementById('submit');
  const errorBox = document.getElementById('error');
  const done = document.getElementById('done');

  // The password becomes the key guarding this person's Worker. Deriving it here
  // means the server only ever sees the key, never the password.
  async function deriveKey(name, secret) {
    const bytes = new TextEncoder();
    const material = await crypto.subtle.importKey(
      'raw', bytes.encode(secret), 'PBKDF2', false, ['deriveBits']);
    const bits = await crypto.subtle.deriveBits({
      name: 'PBKDF2', salt: bytes.encode(name), iterations: 310000, hash: 'SHA-256',
    }, material, 256);
    return [...new Uint8Array(bits)].map(b => b.toString(16).padStart(2, '0')).join('');
  }

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    errorBox.hidden = true;
    submit.disabled = true;
    submit.textContent = 'Working…';

    try {
      if (password.value.length < 8) throw new Error('Use a password of at least 8 characters.');

      const key = await deriveKey(username.value.trim().toLowerCase(), password.value);

      const response = await fetch('/api/setup', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          token: token.value.trim(),
          username: username.value.trim().toLowerCase(),
          key,
        }),
      });
      const body = await response.json();
      if (!response.ok) throw new Error(body.error || 'Something went wrong.');

      document.getElementById('code').textContent = body.code;
      form.hidden = true;
      done.hidden = false;
    } catch (error) {
      errorBox.textContent = error.message;
      errorBox.hidden = false;
      submit.disabled = false;
      submit.textContent = 'Try again';
    }
  });
</script>
</body>
</html>`;
}
