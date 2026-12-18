import { hidePassword, setBusy } from './account.js';

const HUB = 'https://imforward-hub.beckett-clarke.workers.dev';

const form = document.querySelector('#setup');
const token = document.querySelector('#token');
const username = document.querySelector('#username');
const password = document.querySelector('#password');
const submit = document.querySelector('#submit');
const errorBox = document.querySelector('#error');
const done = document.querySelector('#done');
const instructions = document.querySelector('.permissions');

if (['localhost', '127.0.0.1', '[::1]'].includes(location.hostname)) {
  document.querySelector('#setupIntro').hidden = true;
  document.querySelector('#previewIntro').hidden = false;
}

function showInstructions() {
  instructions.open = true;
  instructions.querySelector('summary').focus({ preventScroll: true });
  document.querySelector('#cloudflare').scrollIntoView({ block: 'start' });
}

if (location.hash === '#cloudflare') showInstructions();
document.querySelector('.token-help').addEventListener('click', (event) => {
  event.preventDefault();
  event.currentTarget.closest('dialog').close();
  showInstructions();
});

// Leave the steps visible here while the dashboard opens in a separate tab.
document.querySelector('#openCloudflare').addEventListener('click', () => {
  instructions.open = true;
});

// The password becomes the key guarding this person's Worker. Deriving it here
// means the server only ever sees the key, never the password.
async function deriveKey(name, secret) {
  const bytes = new TextEncoder();
  const material = await crypto.subtle.importKey(
    'raw', bytes.encode(secret), 'PBKDF2', false, ['deriveBits']);

  const bits = await crypto.subtle.deriveBits({
    name: 'PBKDF2',
    salt: bytes.encode(name),
    iterations: 310000,
    hash: 'SHA-256',
  }, material, 256);

  return [...new Uint8Array(bits)].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  errorBox.hidden = true;
  hidePassword();
  setBusy(submit, true);

  try {
    const name = username.value.trim().toLowerCase();
    const secret = password.value;

    if (secret.length < 8) throw new Error('Use a password of at least 8 characters.');

    const key = await deriveKey(name, secret);

    const response = await fetch(`${HUB}/api/setup`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ token: token.value.trim(), username: name, key }),
    });

    const body = await response.json().catch(() => ({}));
    if (!response.ok) throw new Error(body.error ?? 'Something went wrong.');

    document.querySelector('#code').textContent = body.code;
    password.value = '';
    token.value = '';

    form.hidden = true;
    done.hidden = false;
    done.querySelector('h1').focus();
  } catch (error) {
    errorBox.textContent = error.message;
    errorBox.hidden = false;
  } finally {
    setBusy(submit, false);
  }
});

document.querySelector('#copy').addEventListener('click', async () => {
  const status = document.querySelector('#copyStatus');
  try {
    await navigator.clipboard.writeText(document.querySelector('#code').textContent);
    status.textContent = 'Code copied';
  } catch {
    status.textContent = 'Select the code to copy it manually.';
  }
});
