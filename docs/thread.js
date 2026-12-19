import { avatarFor, contactFor } from './contacts.js';

const header = document.querySelector('#threadHeader');
const contact = document.querySelector('#contact');
const welcome = document.querySelector('#welcome');
const feed = document.querySelector('#messages');
const latest = document.querySelector('#latest');
const find = document.querySelector('#find');
const toggle = document.querySelector('#toggleFind');
const matches = document.querySelector('#matches');
const matchCount = document.querySelector('#matchCount');
const previous = document.querySelector('#previous');
const next = document.querySelector('#next');

const timeFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
const dayFormat = new Intl.DateTimeFormat(undefined, {
  weekday: 'short', month: 'short', day: 'numeric', year: 'numeric',
});

// Limit layout work to the part of the conversation being read. Search covers
// the entire history, including messages outside the rendered range.
export const PAGE = 200;
let messages = [];
// True while older chunks are still arriving behind the rendered messages.
let loadingEarlier = false;
let results = [];
let position = -1;
let startIndex = 0;
let endIndex = 0;

export function close() {
  messages = [];
  loadingEarlier = false;
  clearFind();
  toggle.setAttribute('aria-expanded', 'false');
  contact.replaceChildren();
  feed.replaceChildren();
  header.hidden = feed.hidden = latest.hidden = true;
  welcome.hidden = false;
}

export function start(identity, loading) {
  close();
  contact.append(...identity);
  header.hidden = feed.hidden = false;
  welcome.hidden = true;
  status(loading);
}

export function status(note) {
  find.disabled = toggle.disabled = true;
  feed.replaceChildren(note);
}

export function show(lines, complete = true) {
  messages = lines;
  loadingEarlier = !complete;
  // Search covers the whole history, so it waits until all of it is here.
  find.disabled = toggle.disabled = !complete;
  showLatest();
}

/** Adds the older messages that arrived after the first render, in place. */
export function extend(lines) {
  const added = lines.length - messages.length;
  messages = lines;
  loadingEarlier = false;
  find.disabled = toggle.disabled = false;
  if (added <= 0) return;

  // Keep the reader exactly where they were: the same rows, re-indexed, at the
  // same distance from the bottom of the feed.
  const fromBottom = feed.scrollHeight - feed.scrollTop;
  render(startIndex + added, endIndex + added);
  feed.scrollTop = feed.scrollHeight - fromBottom;
  updateLatest();
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  node.className = className;
  if (text) node.textContent = text;
  return node;
}

function messageRow(index, date, grouped) {
  const message = messages[index];
  const row = el('article', 'message');
  row.dataset.index = index;
  row.classList.toggle('is-mine', message.fromMe);
  row.classList.toggle('grouped', grouped);
  const author = message.fromMe ? 'You' : contactFor(message.handle)?.name || message.handle || 'Unknown';
  row.setAttribute('aria-label', author);

  const bubble = el('div', 'bubble', message.text || (message.attachment ? 'Attachment' : 'No text'));
  bubble.dir = 'auto';
  if (!message.text) bubble.classList.add('missing');
  const stamp = el('time', 'message-time', timeFormat.format(date));
  stamp.dateTime = date.toISOString();
  row.append(bubble, stamp);
  return row;
}

function pageButton(label, target) {
  const button = el('button', 'page-button', label);
  button.type = 'button';
  button.addEventListener('click', () => {
    clearFind();
    renderAround(target);
    feed.focus({ preventScroll: true });
  });
  return button;
}

function renderAround(index) {
  const start = Math.max(0, Math.min(index - PAGE / 2, messages.length - PAGE));
  render(start, Math.min(messages.length, start + PAGE));
  feed.querySelector(`[data-index="${index}"]`).scrollIntoView({ block: 'center' });
  updateLatest();
}

function render(start, end) {
  startIndex = start;
  endIndex = end;
  const title = contact.querySelector('h1').textContent;
  const fragment = document.createDocumentFragment();
  if (startIndex) fragment.append(pageButton('Earlier messages', startIndex - 1));
  else if (loadingEarlier) fragment.append(el('div', 'day-separator', 'Loading earlier messages…'));

  let previousDay;
  for (let i = startIndex; i < endIndex; i++) {
    const message = messages[i];
    const before = messages[i - 1];
    const date = new Date(message.date * 1000);
    const day = dayFormat.format(date);
    const grouped = day === previousDay && before.fromMe === message.fromMe
      && before.handle === message.handle && message.date - before.date < 300;

    if (day !== previousDay) fragment.append(el('div', 'day-separator', day));
    if (!grouped && !message.fromMe && message.handle) {
      const card = contactFor(message.handle);
      const name = card?.name || message.handle;
      if (name !== title) {
        const sender = el('div', 'sender', name);
        if (card?.photo) sender.prepend(avatarFor(name, 0, card.photo));
        fragment.append(sender);
      }
    }
    fragment.append(messageRow(i, date, grouped));
    previousDay = day;
  }

  if (endIndex < messages.length) fragment.append(pageButton('Later messages', endIndex));
  feed.replaceChildren(fragment);
}

function updateLatest() {
  latest.hidden = !messages.length || (endIndex === messages.length &&
    feed.scrollHeight - feed.scrollTop - feed.clientHeight < 160);
}

function showLatest() {
  clearFind();
  renderAround(messages.length - 1);
  feed.scrollTop = feed.scrollHeight;
  updateLatest();
}

function clearFind(resetInput = true) {
  if (resetInput) find.value = '';
  results = [];
  position = -1;
  matches.hidden = true;
  clearHighlight();
}

function clearHighlight() {
  const highlight = feed.querySelector('mark');
  if (highlight) highlight.replaceWith(highlight.textContent);
}

function selectMatch(offset) {
  if (!results.length) return;
  position = (position + offset + results.length) % results.length;
  matchCount.textContent = `${position + 1} of ${results.length}`;
  const { index, from, to } = results[position];
  clearHighlight();
  if (index < startIndex || index >= endIndex) renderAround(index);
  const bubble = feed.querySelector(`[data-index="${index}"] .bubble`);
  const text = bubble.textContent;
  const mark = el('mark', '', text.slice(from, to));
  bubble.replaceChildren(text.slice(0, from), mark, text.slice(to));
  mark.scrollIntoView({ block: 'center' });
}

find.addEventListener('input', () => {
  const query = find.value.trim();
  clearFind(false);
  if (!query) return;
  const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'iu');
  messages.forEach(({ text }, index) => {
    const match = pattern.exec(text || '');
    if (match) results.push({ index, from: match.index, to: match.index + match[0].length });
  });
  matches.hidden = false;
  previous.disabled = next.disabled = results.length < 2;
  if (results.length) selectMatch(0);
  else matchCount.textContent = 'No matches';
});

function toggleSearch() {
  const expanded = toggle.getAttribute('aria-expanded') === 'true';
  toggle.setAttribute('aria-expanded', String(!expanded));
  if (expanded) clearFind();
  else find.focus();
}

find.addEventListener('keydown', (event) => {
  if (event.key === 'Enter') selectMatch(event.shiftKey ? -1 : 1);
  if (event.key === 'Escape') {
    clearFind();
    if (toggle.getAttribute('aria-expanded') === 'true') {
      toggleSearch();
      toggle.focus();
    }
  }
});

previous.addEventListener('click', () => selectMatch(-1));
next.addEventListener('click', () => selectMatch(1));
toggle.addEventListener('click', toggleSearch);
feed.addEventListener('scroll', updateLatest);
latest.addEventListener('click', showLatest);

// Keep the active search result in view when the keyboard or orientation changes.
new ResizeObserver(() => {
  feed.querySelector('mark')?.scrollIntoView({ block: 'center' });
  updateLatest();
}).observe(feed);
