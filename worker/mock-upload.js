// Stand-in for the deployed Worker's /upload/ endpoint, so the Mac client can
// be exercised without a Cloudflare account.
const http = require('http');
const fs = require('fs');
const path = require('path');

const ROOT = process.argv[2] || '/tmp/imf-mock';
const KEY = process.argv[3] || 'test-key';
const PORT = 8098;

http.createServer((request, response) => {
  if (!request.url.startsWith('/upload/')) {
    response.writeHead(404).end('not found');
    return;
  }
  if (request.method !== 'PUT') {
    response.writeHead(405).end('method not allowed');
    return;
  }
  if (request.headers['x-imforward-key'] !== KEY) {
    response.writeHead(403).end('forbidden');
    return;
  }

  const key = decodeURIComponent(request.url.slice('/upload/'.length));
  if (key.split('/').some((part) => !part || part === '..')) {
    response.writeHead(400).end('bad key');
    return;
  }

  const target = path.join(ROOT, key);
  fs.mkdirSync(path.dirname(target), { recursive: true });

  const chunks = [];
  request.on('data', (chunk) => chunks.push(chunk));
  request.on('end', () => {
    fs.writeFileSync(target, Buffer.concat(chunks));
    response.writeHead(204).end();
  });
}).listen(PORT, '127.0.0.1', () => {
  console.log(`mock upload server on http://127.0.0.1:${PORT}`);
});
