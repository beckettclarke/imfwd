const HUB = 'https://imforward-hub.beckett-clarke.workers.dev';
const ITERATIONS = 310000;

const SESSION_KEY = 'imforward.session';

const loginView = document.querySelector('#login');
const loginForm = document.querySelector('#loginForm');
const loginButton = document.querySelector('#loginButton');
const loginError = document.querySelector('#loginError');
const appView = document.querySelector('#app');

const listEl = document.querySelector('#chatList');
const headerEl = document.querySelector('#threadHeader');
const messagesEl = document.querySelector('#messages');
const searchEl = document.querySelector('#search');

const state = {
  session: null,
  chats: [],
  current: null,
  messages: [],
};

const timeFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
const dayFormat = new Intl.DateTimeFormat(undefined, {
  weekday: 'short', month: 'short', day: 'numeric', year: 'numeric',
});

const chatTitle = (chat) => chat.displayName || chat.identifier || 'Unknown';

// --- session -----------------------------------------------------------------

function loadSession() {
  try {
    state.session = JSON.parse(localStorage.getItem(SESSION_KEY) ?? 'null');
  } catch {
    state.session = null;
  }
}

function saveSession(session) {
  state.session = session;
  localStorage.setItem(SESSION_KEY, JSON.stringify(session));
}

function clearSession() {
  state.session = null;
  localStorage.removeItem(SESSION_KEY);
}

// The password never leaves the browser. It becomes the key that authorises
// reads from this person's Worker; the hub only ever sees a hash of it.
async function deriveKey(username, password) {
  const bytes = new TextEncoder();
  const material = await crypto.subtle.importKey(
    'raw', bytes.encode(password), 'PBKDF2', false, ['deriveBits']);

  const bits = await crypto.subtle.deriveBits({
    name: 'PBKDF2',
    salt: bytes.encode(username),
    iterations: ITERATIONS,
    hash: 'SHA-256',
  }, material, 256);

  return [...new Uint8Array(bits)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

async function signIn(username, password) {
  const key = await deriveKey(username, password);

  const response = await fetch(`${HUB}/api/login`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ username, key }),
  });
  const body = await response.json().catch(() => ({}));

  if (!response.ok) throw new Error(body.error ?? 'Could not sign in.');

  return { username, key, workerUrl: body.workerUrl };
}

// --- data --------------------------------------------------------------------

async function api(path, options = {}) {
  if (!state.session) throw new Error('Not signed in.');

  const response = await fetch(`${state.session.workerUrl}${path}`, {
    ...options,
    headers: {
      ...(options.headers ?? {}),
      'x-imforward-key': state.session.key,
    },
  });

  if (response.status === 401) {
    clearSession();
    showLogin('Your session expired. Sign in again.');
    throw new Error('Session expired.');
  }

  return response;
}

async function refresh() {
  try {
    const response = await api('/index.json');
    if (!response.ok) throw new Error(`index.json returned ${response.status}`);

    const index = await response.json();
    state.chats = index.chats ?? [];
    renderChats();

    const id = Number(location.hash.replace(/^#\/?/, ''));
    if (id) await openChat(id);
  } catch (error) {
    listEl.replaceChildren(emptyState('Could not load your messages.'));
    console.error(error);
  }
}

// --- rendering ---------------------------------------------------------------

function renderChats() {
  const query = searchEl.value.trim().toLowerCase();

  const chats = state.chats
    .filter((chat) => !query || chatTitle(chat).toLowerCase().includes(query))
    .sort((a, b) => (b.chunks.at(-1)?.lastRowid ?? 0) - (a.chunks.at(-1)?.lastRowid ?? 0));

  if (!chats.length) {
    listEl.replaceChildren(emptyState(query ? 'No chats match.' : 'No chats yet.'));
    return;
  }

  const fragment = document.createDocumentFragment();
  for (const chat of chats) {
    const button = document.createElement('button');
    button.className = 'chat' + (chat.id === state.current?.id ? ' is-active' : '');
    button.type = 'button';

    const title = document.createElement('span');
    title.className = 'chat-title';
    title.textContent = chatTitle(chat);

    const count = document.createElement('span');
    count.className = 'chat-count';
    count.textContent = chat.messageCount;

    button.append(title, count);
    button.addEventListener('click', () => openChat(chat.id));
    fragment.append(button);
  }
  listEl.replaceChildren(fragment);
}

async function openChat(id) {
  const chat = state.chats.find((item) => item.id === id);
  if (!chat) return;

  if (location.hash !== `#/${id}`) history.replaceState(null, '', `#/${id}`);

  state.current = chat;
  state.messages = [];
  renderChats();
  headerEl.textContent = chatTitle(chat);
  messagesEl.replaceChildren(emptyState('Loading…'));

  try {
    const lines = [];
    for (const chunk of chat.chunks) {
      const response = await api(`/chats/${chat.id}/${chunk.file}`);
      if (!response.ok) throw new Error(`${chunk.file} returned ${response.status}`);

      const text = await response.text();
      for (const line of text.split('\n')) {
        if (!line) continue;
        try {
          lines.push(JSON.parse(line));
        } catch {
          // A truncated tail line is skipped rather than dropping the thread.
        }
      }
    }

    state.messages = lines.sort((a, b) => a.date - b.date || a.id - b.id);
    renderMessages();
  } catch (error) {
    messagesEl.replaceChildren(emptyState('Could not load this thread.'));
    console.error(error);
  }
}

function renderMessages() {
  const query = searchEl.value.trim().toLowerCase();
  const messages = query
    ? state.messages.filter((message) => (message.text ?? '').toLowerCase().includes(query))
    : state.messages;

  if (!messages.length) {
    messagesEl.replaceChildren(emptyState(query ? 'No messages match.' : 'No messages.'));
    return;
  }

  const fragment = document.createDocumentFragment();
  let previousDay = '';

  for (const message of messages) {
    const date = new Date(message.date * 1000);
    const day = dayFormat.format(date);

    if (day !== previousDay) {
      previousDay = day;
      const separator = document.createElement('div');
      separator.className = 'day-separator';
      separator.textContent = day;
      fragment.append(separator);
    }

    const row = document.createElement('article');
    row.className = 'message' + (message.fromMe ? ' is-mine' : '');

    const meta = document.createElement('div');
    meta.className = 'message-meta';
    meta.textContent = message.fromMe ? 'You' : (message.handle ?? 'Unknown');

    const stamp = document.createElement('span');
    stamp.className = 'message-time';
    stamp.textContent = timeFormat.format(date);
    meta.append(stamp);

    const body = document.createElement('div');
    body.className = 'message-body';
    body.textContent = message.text || '\u00A0';

    row.append(meta, body);
    fragment.append(row);
  }

  messagesEl.replaceChildren(fragment);
  messagesEl.scrollTop = messagesEl.scrollHeight;
}

function emptyState(text) {
  const element = document.createElement('p');
  element.className = 'empty';
  element.textContent = text;
  return element;
}

// --- view switching ----------------------------------------------------------

function showLogin(message = '') {
  appView.hidden = true;
  loginView.hidden = false;
  loginError.hidden = !message;
  loginError.textContent = message;
}

function showApp() {
  loginView.hidden = true;
  appView.hidden = false;
}

// --- wiring ------------------------------------------------------------------

loginForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  loginError.hidden = true;
  loginButton.disabled = true;
  loginButton.textContent = 'Signing in…';

  try {
    const username = document.querySelector('#username').value.trim().toLowerCase();
    const password = document.querySelector('#password').value;

    const session = await signIn(username, password);
    saveSession(session);
    document.querySelector('#password').value = '';
    showApp();
    await refresh();
  } catch (error) {
    loginError.textContent = error.message;
    loginError.hidden = false;
  } finally {
    loginButton.disabled = false;
    loginButton.textContent = 'Sign in';
  }
});

document.querySelector('#signOut').addEventListener('click', () => {
  clearSession();
  location.hash = '';
  showLogin();
});

searchEl.addEventListener('input', () => {
  renderChats();
  renderMessages();
});

addEventListener('hashchange', () => {
  const id = Number(location.hash.replace(/^#\/?/, ''));
  if (id && id !== state.current?.id) openChat(id);
});

addEventListener('DOMContentLoaded', async () => {
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('sw.js').catch(() => {});
  }

  loadSession();

  if (!state.session) {
    showLogin();
    return;
  }

  // A stored session can outlive a changed password, so probe before showing UI.
  try {
    const probe = await api('/index.json', { method: 'HEAD' });
    if (!probe.ok) throw new Error('rejected');
    showApp();
    await refresh();
  } catch {
    showLogin('Sign in to continue.');
  }
});
