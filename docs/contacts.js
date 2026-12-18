// Only populated from the current archive. Contact photos never need a public URL.
let cards = new Map();
let revision;

export function clearContacts() {
  cards.clear();
  revision = undefined;
}

export async function loadContacts(nextRevision, api, signal) {
  if (nextRevision === revision) return;
  clearContacts();
  if (!nextRevision) return;
  try {
    const response = await api('/chats/contacts.json', { signal, cache: 'no-store' });
    if (!response.ok) return;
    const contacts = await response.json();
    if (signal.aborted) return;
    cards = new Map(Object.entries(contacts));
    revision = nextRevision;
  } catch {
    // Reading messages still works while the optional contact file is unavailable.
  }
}

function address(identifier) {
  return identifier?.split(';').at(-1) || '';
}

export function contactFor(identifier) {
  return cards.get(address(identifier));
}

export function chatTitle(chat) {
  return contactFor(chat.identifier)?.name || chat.displayName || address(chat.identifier) || 'Unknown';
}

export function matchesChat(chat, query) {
  if (!query) return true;
  const names = [chatTitle(chat), chat.displayName, chat.identifier];
  if (names.some(value => value?.toLowerCase().includes(query))) return true;
  const digits = query.replace(/\D/g, '');
  return digits && /^[+\d ().-]+$/.test(query) &&
    address(chat.identifier).replace(/\D/g, '').includes(digits);
}

export function avatarFor(name, id, photo) {
  const avatar = document.createElement('span');
  avatar.className = 'avatar';
  avatar.setAttribute('aria-hidden', 'true');
  avatar.dataset.color = Math.abs(id) % 6;
  if (/^chat\d+$/.test(name)) {
    avatar.innerHTML = '<svg class="icon"><use href="symbols.svg#group"/></svg>';
  } else if (/^\+?[\d ()-]+$/.test(name) || name === 'Unknown') {
    avatar.innerHTML = '<svg class="icon"><use href="symbols.svg#user"/></svg>';
  } else {
    const parts = name.split('@')[0].trim().split(/\s+/);
    avatar.textContent = parts.slice(0, 2).map(word => [...word][0]).join('').toUpperCase();
  }
  if (photo) {
    const img = document.createElement('img');
    img.alt = '';
    img.loading = 'lazy';
    img.addEventListener('error', () => img.remove());
    img.src = 'data:image/jpeg;base64,' + photo;
    avatar.append(img);
  }
  return avatar;
}
