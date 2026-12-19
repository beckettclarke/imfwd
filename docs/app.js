import { avatarFor, chatTitle, clearContacts, contactFor, loadContacts, matchesChat } from './contacts.js';
import * as thread from './thread.js';
import { hidePassword, setBusy } from './account.js';

const HUB = 'https://imforward-hub.beckett-clarke.workers.dev';
const ITERATIONS = 310000;

// SetupApp's “Open my messages” serves the export alongside the UI on loopback.
const localViewer = location.origin === 'http://127.0.0.1:8465';
const SESSION_KEY = 'imforward.session';

const loginView = document.querySelector('#login');
const loginForm = document.querySelector('#loginForm');
const loginButton = document.querySelector('#loginButton');
const loginError = document.querySelector('#loginError');
const appView = document.querySelector('#app');

const listEl = document.querySelector('#chatList');
const searchEl = document.querySelector('#search');
const refreshButton = document.querySelector('#refresh');
const syncTime = document.querySelector('#syncTime');

const state = {
  session: null,
  chats: [],
  current: null,
  loadingChat: null,
  loadingIndex: null,
};

const lastRow = (chat) => chat.chunks.at(-1)?.lastRowid ?? 0;
const routeId = () => Number(location.hash.replace(/^#\/?/, ''));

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
// reads from this person's Worker; the hub stores only a hash of it.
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
  if (localViewer) return fetch(path, { ...options, cache: 'no-store' });
  if (!state.session) throw new Error('Not signed in.');

  const response = await fetch(`${state.session.workerUrl}${path}`, {
    ...options,
    headers: {
      ...(options.headers ?? {}),
      'x-imforward-key': state.session.key,
    },
  });

  options.signal?.throwIfAborted();
  if (response.status === 401) {
    clearSession();
    showLogin('Your session expired. Sign in again.');
    throw new Error('Session expired.');
  }

  return response;
}

async function refresh() {
  state.loadingIndex?.abort();
  state.loadingIndex = new AbortController();
  const { signal } = state.loadingIndex;
  refreshButton.disabled = true;
  if (!state.chats.length) {
    searchEl.disabled = true;
    listEl.replaceChildren(notice('Loading conversations…'));
  }

  try {
    const response = await api('/index.json', { signal });
    // A newly linked Mac may not have uploaded its first index yet.
    if (response.status !== 404 && !response.ok) throw new Error('Index unavailable');
    const index = response.ok ? await response.json() : {};
    if (signal.aborted) return;
    await loadContacts(index.contactRevision, api, signal);
    if (signal.aborted) return;
    state.chats = (index.chats ?? []).sort((a, b) => lastRow(b) - lastRow(a));
    document.querySelector('#accountName').textContent = localViewer ? 'This Mac' : state.session.username;
    document.querySelector('#selectPrompt').hidden = !state.chats.length;
    const synced = new Date(index.generatedAt);
    syncTime.textContent = Number.isFinite(synced.getTime())
      ? (localViewer ? 'Exported ' : 'Updated ') + synced.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : '';
    searchEl.disabled = !state.chats.length;
    renderChats();
    selectChat(routeId());
  } catch {
    if (signal.aborted) return;
    if (state.chats.length) {
      syncTime.textContent = 'Couldn’t refresh messages';
    } else {
      listEl.replaceChildren(notice('Couldn’t load conversations.', refresh));
    }
  } finally {
    if (!signal.aborted) refreshButton.disabled = false;
  }
}

function notice(text, retry) {
  const note = document.createElement('div');
  note.className = 'notice';
  note.setAttribute('role', 'status');
  note.textContent = text;
  if (retry) {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = 'Try again';
    button.addEventListener('click', retry);
    note.append(button);
  }
  return note;
}

// The Mac computes messageCount from chunks, so it can be absent in the JSON.
function contact(chat, heading = false) {
  const name = chatTitle(chat);
  const total = chat.messageCount ?? chat.chunks.reduce((sum, chunk) => sum + chunk.count, 0);
  const count = total.toLocaleString() + (total === 1 ? ' message' : ' messages');
  const avatar = avatarFor(name, chat.id, contactFor(chat.identifier)?.photo);
  const info = document.createElement(heading ? 'div' : 'span');
  info.className = 'chat-info';
  const title = document.createElement(heading ? 'h1' : 'strong');
  title.textContent = name;
  title.title = name;
  const detail = document.createElement('span');
  detail.textContent = [chat.service, count].filter(Boolean).join(' · ');
  info.append(title, detail);
  return [avatar, info];
}

function renderChats() {
  const query = searchEl.value.trim().toLowerCase();
  const fragment = document.createDocumentFragment();
  for (const chat of state.chats) {
    if (!matchesChat(chat, query)) continue;
    const button = document.createElement('button');
    button.className = 'chat';
    button.type = 'button';
    button.dataset.id = chat.id;
    if (state.current?.id === chat.id) button.setAttribute('aria-current', 'true');
    button.append(...contact(chat));
    button.addEventListener('click', () => {
      if (state.current?.id === chat.id) return;
      // One history entry for the thread lets Android Back return to the list.
      const url = '#/' + chat.id;
      if (state.current) history.replaceState(history.state, '', url);
      else history.pushState({ fromList: true }, '', url);
      const keyboard = button.matches(':focus-visible');
      selectChat(chat.id);
      // When the mobile list disappears, keep keyboard navigation in the thread.
      if (keyboard) document.querySelector('#back').focus({ preventScroll: true });
    });
    fragment.append(button);
  }
  if (!fragment.childElementCount) {
    const empty = localViewer ? 'No messages in this export.'
      : 'No messages yet. Turn on background sync on your Mac, then refresh.';
    fragment.append(notice(query ? 'No conversations found.' : empty));
  }
  listEl.replaceChildren(fragment);
}

async function selectChat(id) {
  state.loadingChat?.abort();
  const previousButton = listEl.querySelector('[aria-current]');
  const chat = state.chats.find(item => item.id === id);
  state.current = chat;
  appView.classList.toggle('has-chat', !!chat);
  previousButton?.removeAttribute('aria-current');
  const button = listEl.querySelector(`[data-id="${id}"]`);
  button?.setAttribute('aria-current', 'true');
  if (!chat) {
    thread.close();
    previousButton?.focus({ preventScroll: true });
    return;
  }

  state.loadingChat = new AbortController();
  const { signal } = state.loadingChat;
  thread.start(contact(chat, true), notice('Loading messages…'));
  try {
    // Newest first: the thread opens at its latest messages, so render as soon
    // as there is a screenful and fetch the older chunks behind it.
    const chunks = chat.chunks;
    let next = chunks.length;
    let recent = [];
    while (next > 0 && recent.length < thread.PAGE) {
      next -= 1;
      recent = (await fetchChunk(chat, chunks[next], signal)).concat(recent);
    }
    if (signal.aborted) return;
    if (!recent.length) {
      thread.status(notice('No messages in this conversation.'));
      return;
    }
    thread.show(sortMessages(recent), next === 0);
    if (next === 0) return;

    const older = await fetchAll(chat, chunks.slice(0, next), signal);
    if (signal.aborted) return;
    thread.extend(sortMessages(older.flat().concat(recent)));
  } catch {
    if (!signal.aborted) thread.status(notice('Couldn’t load messages.', () => selectChat(chat.id)));
  }
}

const sortMessages = (lines) => lines.sort((a, b) => a.date - b.date || a.id - b.id);

// Chunks never change once full, and the last one only grows, so a chunk is
// reusable while its message count matches the index. Bounded so browsing many
// long threads does not hold the whole archive in memory.
const chunkCache = new Map();
const CACHE_LIMIT = 150000;
let cachedMessages = 0;

async function fetchChunk(chat, chunk, signal) {
  const key = `${chat.id}/${chunk.file}`;
  const hit = chunkCache.get(key);
  if (hit?.count === chunk.count) {
    chunkCache.delete(key);
    chunkCache.set(key, hit);
    return hit.lines;
  }

  const response = await api(`/chats/${chat.id}/${chunk.file}`, { signal });
  if (!response.ok) throw new Error('Chunk unavailable');
  const lines = [];
  for (const line of (await response.text()).split('\n')) {
    if (!line) continue;
    try {
      lines.push(JSON.parse(line));
    } catch {
      // A truncated tail line is skipped rather than dropping the thread.
    }
  }

  if (hit) {
    chunkCache.delete(key);
    cachedMessages -= hit.lines.length;
  }
  chunkCache.set(key, { count: chunk.count, lines });
  cachedMessages += lines.length;
  for (const [oldKey, entry] of chunkCache) {
    if (cachedMessages <= CACHE_LIMIT || oldKey === key) break;
    chunkCache.delete(oldKey);
    cachedMessages -= entry.lines.length;
  }
  return lines;
}

// A few requests at a time: one by one is slow on a long thread, and firing
// every chunk at once starves the rest of the page on a phone connection.
async function fetchAll(chat, chunks, signal) {
  const results = new Array(chunks.length);
  let cursor = 0;
  const worker = async () => {
    while (cursor < chunks.length && !signal.aborted) {
      const index = cursor++;
      results[index] = await fetchChunk(chat, chunks[index], signal);
    }
  };
  await Promise.all(Array.from({ length: Math.min(6, chunks.length) }, worker));
  return results;
}

function showLogin(message = '') {
  state.loadingIndex?.abort();
  state.chats = [];
  clearContacts();
  selectChat(null);
  searchEl.value = '';
  document.querySelector('dialog[open]')?.close();
  listEl.replaceChildren();
  syncTime.textContent = '';
  document.querySelector('#accountName').textContent = '';
  appView.hidden = true;
  loginView.hidden = false;
  loginError.hidden = !message;
  loginError.textContent = message;
}

function showApp() {
  loginView.hidden = true;
  appView.hidden = false;
  document.querySelector('#selectPrompt').hidden = true;
}

loginForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  loginError.hidden = true;
  hidePassword();
  setBusy(loginButton, true);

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
    setBusy(loginButton, false);
  }
});

document.querySelector('#signOut').addEventListener('click', () => {
  clearSession();
  history.replaceState(null, '', location.pathname + location.search);
  showLogin();
});

document.querySelector('#back').addEventListener('click', () => {
  if (history.state?.fromList) {
    history.back();
  } else {
    history.replaceState(null, '', location.pathname + location.search);
    selectChat(null);
  }
});

searchEl.addEventListener('input', renderChats);
refreshButton.addEventListener('click', refresh);
addEventListener('hashchange', () => {
  if (localViewer || state.session) selectChat(routeId());
});

if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {});

if (localViewer) {
  document.querySelector('#signOut').hidden = true;
  document.querySelector('#setupSync').hidden = false;
} else {
  loadSession();
}
if (localViewer || state.session) {
  showApp();
  refresh();
} else {
  showLogin();
}
