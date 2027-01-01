// Development only: serves ui/ on 127.0.0.1 and bridges it to qai-server, so the app can be driven in a browser.
const http = require('http'), fs = require('fs'), path = require('path'), crypto = require('crypto'), readline = require('readline');
const { spawn } = require('child_process');
const port = Number(process.env.PORT || 4178), token = process.env.QAI_TOKEN || crypto.randomBytes(12).toString('hex');
const root = path.join(__dirname, '..'), ui = path.join(__dirname, 'ui');
const child = spawn(process.env.QAI_SERVER_BIN || path.join(root, '.build-server', 'debug', 'qai-server'), [], { env: { ...process.env, QAI_RESOURCES: path.join(root, 'Resources') }, stdio: ['pipe', 'pipe', 'inherit'] });
const clients = new Set();
readline.createInterface({ input: child.stdout }).on('line', (line) => { for (const res of clients) res.write(`data: ${line}\n\n`); });
child.on('exit', (code) => { console.error('qai-server exited', code); process.exit(1); });
const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2' };

http.createServer((req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1');
  if (!/^(127\.0\.0\.1|localhost)(:\d+)?$/.test(req.headers.host || '')) return res.writeHead(403).end();
  if (url.pathname === '/events' || url.pathname === '/call') {
    if (url.searchParams.get('token') !== token) return res.writeHead(401).end();
    if (url.pathname === '/events') { res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache' }); res.write(':\n\n'); clients.add(res); req.on('close', () => clients.delete(res)); return; }
    let body = ''; req.on('data', (d) => (body += d)); req.on('end', () => { try { child.stdin.write(JSON.stringify(JSON.parse(body)) + '\n'); res.writeHead(204).end(); } catch { res.writeHead(400).end(); } });
    return;
  }
  const file = path.join(ui, path.normalize(url.pathname === '/' ? 'index.html' : url.pathname));
  if (!file.startsWith(ui + path.sep)) return res.writeHead(403).end();
  fs.readFile(file, (err, data) => err ? res.writeHead(404).end() : res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' }).end(data));
}).listen(port, '127.0.0.1', () => console.log(`http://127.0.0.1:${port}/?token=${token}`));
