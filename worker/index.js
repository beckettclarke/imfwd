const COOKIE = 'imf';

/**
 * Serves one person's message archive out of R2.
 *
 * The web app lives on GitHub Pages, not here, so every read has to work
 * cross-origin: the browser sends the key in a header and this Worker answers
 * with the right CORS headers. The cookie path is kept for the case where
 * someone opens the Worker's own URL directly.
 */
export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') return preflight(env);

    if (url.pathname === '/auth') return signIn(url, env);

    // Machine-to-machine, with its own key so a read credential can never write.
    if (url.pathname.startsWith('/upload/')) return accept(url, request, env);

    if (!(await isAuthorised(request, env))) {
      return new Response('IMForward is locked. Sign in first.\n', {
        status: 401,
        headers: { 'content-type': 'text/plain; charset=utf-8', ...cors(env) },
      });
    }

    if (url.pathname === '/index.json' || url.pathname.startsWith('/chats/')) {
      return fromBucket(url, request, env);
    }

    // No app shell here any more — the frontend is on GitHub Pages.
    const target = env.PAGES_ORIGIN ?? '';
    if (target) {
      return new Response(null, { status: 302, headers: { location: target, ...cors(env) } });
    }

    return new Response('not found', { status: 404, headers: cors(env) });
  },
};

async function signIn(url, env) {
  const key = url.searchParams.get('key') ?? '';
  if (!equal(key, env.IMFORWARD_SECRET ?? '')) {
    return new Response('forbidden', { status: 403 });
  }

  const value = await hmac(env.IMFORWARD_SECRET, 'session');
  return new Response(null, {
    status: 302,
    headers: {
      'set-cookie': `${COOKIE}=${value}; Path=/; HttpOnly; Secure; SameSite=Lax; Max-Age=31536000`,
      location: env.PAGES_ORIGIN ?? '/',
    },
  });
}

async function accept(url, request, env) {
  if (!equal(request.headers.get('x-imforward-key') ?? '', env.IMFORWARD_UPLOAD_KEY ?? '')) {
    return new Response('forbidden', { status: 403 });
  }
  if (request.method !== 'PUT') {
    return new Response('method not allowed', { status: 405 });
  }

  const key = decodeURIComponent(url.pathname.slice('/upload/'.length));
  if (!key || key.split('/').some((part) => !part || part === '..')) {
    return new Response('bad key', { status: 400 });
  }

  await env.BUCKET.put(key, request.body, {
    httpMetadata: { contentType: 'application/octet-stream' },
  });
  return new Response(null, { status: 204 });
}

async function isAuthorised(request, env) {
  // Header first: that is how the GitHub Pages app authenticates, and it works
  // cross-origin in a way a cookie cannot.
  const header = request.headers.get('x-imforward-key') ?? '';
  if (header) return equal(header, env.IMFORWARD_SECRET ?? '');

  if (!env.IMFORWARD_SECRET) return false;

  const cookies = request.headers.get('cookie') ?? '';
  const pair = cookies
    .split(';')
    .map((part) => part.trim())
    .find((part) => part.startsWith(`${COOKIE}=`));
  if (!pair) return false;

  const value = decodeURIComponent(pair.slice(COOKIE.length + 1));
  return equal(value, await hmac(env.IMFORWARD_SECRET, 'session'));
}

async function fromBucket(url, request, env) {
  const key = url.pathname.replace(/^\/+/, '');
  if (!key) return new Response('not found', { status: 404 });

  const object = await env.BUCKET.get(key);
  if (!object) return new Response('not found', { status: 404, headers: cors(env) });

  const headers = new Headers(cors(env));
  object.writeHttpMetadata(headers);
  headers.set('etag', object.httpEtag);
  headers.set('cache-control', 'no-cache');

  return new Response(request.method === 'HEAD' ? null : object.body, { headers });
}

function preflight(env) {
  return new Response(null, {
    status: 204,
    headers: {
      ...cors(env),
      'access-control-allow-methods': 'GET, HEAD, OPTIONS',
      'access-control-allow-headers': 'x-imforward-key, content-type',
      'access-control-max-age': '86400',
    },
  });
}

function cors(env) {
  const origin = env.PAGES_ORIGIN;
  if (!origin) return {};
  return { 'access-control-allow-origin': origin, vary: 'Origin' };
}

async function hmac(secret, message) {
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const digest = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(message));
  return [...new Uint8Array(digest)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

function equal(a, b) {
  if (a.length !== b.length) return false;
  let difference = 0;
  for (let i = 0; i < a.length; i += 1) difference |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return difference === 0;
}
