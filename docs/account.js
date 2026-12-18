const password = document.querySelector('#password');
const reveal = document.querySelector('#reveal');

export function hidePassword() {
  password.type = 'password';
  reveal.setAttribute('aria-label', 'Show password');
  reveal.querySelector('use').setAttribute('href', 'symbols.svg#eye');
}

reveal.addEventListener('click', () => {
  if (password.type === 'text') return hidePassword();
  password.type = 'text';
  reveal.setAttribute('aria-label', 'Hide password');
  reveal.querySelector('use').setAttribute('href', 'symbols.svg#eye-off');
});

export function setBusy(button, busy) {
  button.disabled = busy;
  button.setAttribute('aria-busy', String(busy));
  button.querySelector('span').textContent = busy ? button.dataset.busy : button.dataset.label;
}

const guide = document.createElement('dialog');
guide.className = 'guide';
guide.setAttribute('aria-labelledby', 'guideTitle');
guide.innerHTML = `
  <form method="dialog">
    <h2 id="guideTitle">Setup guide</h2>
    <button type="submit" class="icon-button" aria-label="Close guide" autofocus>
      <svg class="icon" aria-hidden="true"><use href="symbols.svg#close"/></svg>
    </button>
  </form>
  <ol>
    <li>
      <strong>Open IMForward on your Mac</strong>
      <p>Grant Full Disk Access. For names and photos, turn on “Sync contact names and photos”. Then choose “Open my messages”.</p>
    </li>
    <li>
      <strong>Create your account here</strong>
      <p>Use a Cloudflare API token to set up storage and get a six-digit code.
        <a class="token-help" href="setup.html#cloudflare">How to create a token</a></p>
    </li>
    <li>
      <strong>Link your Mac</strong>
      <p>Enter the code in the Mac app. Choose “Link this Mac”, then “Turn on background sync”.</p>
    </li>
    <li>
      <strong>Sign in on any device</strong>
      <p>Use your IMForward username and password to read your messages.</p>
    </li>
  </ol>
  <a class="primary" href="setup.html">Create an account
    <svg class="icon" aria-hidden="true"><use href="symbols.svg#arrow"/></svg>
  </a>
`;
document.body.append(guide);
for (const button of document.querySelectorAll('.guide-button')) {
  button.addEventListener('click', () => {
    const signingIn = !!button.closest('#login');
    guide.querySelector('.primary').hidden = !signingIn;
    guide.querySelector('.token-help').hidden = !signingIn && !document.querySelector('#setup:not([hidden])');
    guide.showModal();
  });
}
