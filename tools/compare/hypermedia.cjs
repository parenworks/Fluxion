// Same Node HTTP server and SQLite path for the two hypermedia libraries.
const {randomBytes} = require('node:crypto');
const {readFileSync} = require('node:fs');
const {createServer} = require('node:http');
const {DatabaseSync} = require('node:sqlite');
const {join} = require('node:path');

const htmx = process.argv[2] === 'htmx';
const tasks = Number(process.env.FX_TASKS || 12);
if (![12, 100, 1000].includes(tasks)) throw Error('Unsupported board size');
const db = new DatabaseSync('/tmp/tasks.db');
db.exec(readFileSync(join(__dirname, 'board.sql'), 'utf8').replace(':task_count', tasks));
const toggle = db.prepare('UPDATE tasks SET edits = edits + 1 WHERE id = ?');
const snapshot = db.prepare('SELECT edits FROM tasks ORDER BY id');
const sessions = new Map();
const streams = new Set();
const scripts = new Map((htmx ? ['htmx.js', 'sse.js'] : ['datastar.js'])
  .map(name => [`/${name}`, readFileSync(join(__dirname, 'assets', name))]));

function board() {
  const edits = snapshot.all().map(row => row.edits);
  const revision = edits.reduce((a, b) => a + b);
  const open = edits.filter(n => n % 2 === 0).length;
  const rows = edits.map((n, i) => `<li>Task ${i + 1}: ${n % 2 ? 'done' : 'open'}</li>`);
  return `<section id="board"><output>Revision ${revision}: ${open} open</output><ol>${rows.join('')}</ol></section>`;
}

function page(token) {
  const headers = `{"X-CSRF-Token":"${token}"}`;
  const buttons = Array.from({length: tasks}, (_, i) => {
    const url = `/toggle?id=${i + 1}`;
    const action = htmx ? `hx-post="${url}" hx-swap="none"` :
      `data-on:click="@post('${url}',{headers:{'X-CSRF-Token':'${token}'}})"`;
    return `<button ${action}>Toggle ${i + 1}</button>`;
  }).join('');
  const head = htmx ? '<script src="/htmx.js"></script><script src="/sse.js"></script>' :
    '<script type="module" src="/datastar.js"></script>';
  const body = htmx ? `<body hx-ext="sse" sse-connect="/events" hx-headers='${headers}'>${buttons}<main sse-swap="board">${board()}</main>` :
    `<body data-init="@get('/events')">${buttons}${board()}`;
  return `<!doctype html><html><head><title>Tasks</title>${head}</head>${body}</body></html>`;
}

function event() {
  const html = board();
  return htmx ? `event: board\ndata: ${html}\n\n` :
    `event: datastar-patch-elements\ndata: elements ${html}\n\n`;
}

const server = createServer((req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1');
  req.resume();
  if (scripts.has(url.pathname)) {
    res.writeHead(200, {'Content-Type': 'text/javascript'});
    return res.end(scripts.get(url.pathname));
  }
  if (url.pathname === '/') {
    const id = randomBytes(16).toString('hex');
    const token = randomBytes(16).toString('hex');
    sessions.set(id, token);
    res.writeHead(200, {'Content-Type': 'text/html', 'Set-Cookie': `board=${id}; HttpOnly; SameSite=Lax`});
    return res.end(page(token));
  }
  const token = sessions.get(req.headers.cookie?.match(/board=([a-f0-9]+)/)?.[1]);
  if (token && url.pathname === '/events') {
    res.writeHead(200, {'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store'});
    streams.add(res);
    res.on('close', () => streams.delete(res));
    return res.write(event());
  }
  const id = Number(url.searchParams.get('id'));
  if (req.method === 'POST' && url.pathname === '/toggle' && token &&
      req.headers['x-csrf-token'] === token && Number.isInteger(id) && id >= 1 && id <= tasks) {
    toggle.run(id);
    const update = event();
    for (const stream of streams) stream.write(update);
    return res.writeHead(204).end();
  }
  res.writeHead(404).end();
});
server.listen(24002, '127.0.0.1', () => console.log(`READY ${process.pid} ${process.version}`));
