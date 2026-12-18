const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {once} = require('node:events');
const {createInterface} = require('node:readline');
const {DatabaseSync} = require('node:sqlite');
const {chromium} = require('playwright-core');

const base = 'http://127.0.0.1:24004';
const errors = [];
async function server(app, development, run) {
  const child = development
    ? spawn('./app', ['dev', app], {env: {...process.env, PORT: '24004', TASK_DB: '/tmp/data/tasks.db'},
      stdio: ['ignore', 'pipe', 'inherit']})
    : spawn('bwrap', ['--die-with-parent', '--unshare-pid', '--as-pid-1', '--info-fd', '3',
      '--clearenv', '--setenv', 'HOME', '/data', '--setenv', 'PORT', '24004',
      '--setenv', 'TASK_DB', '/data/tasks.db', '--setenv', 'SESSION_TTL', '600',
      '--ro-bind', '/usr/lib', '/usr/lib', '--symlink', 'usr/lib', '/lib',
      '--symlink', 'usr/lib', '/lib64', '--ro-bind-try', '/etc/ld.so.cache', '/etc/ld.so.cache',
      '--dev', '/dev', '--proc', '/proc', '--tmpfs', '/tmp',
      '--ro-bind', `/tmp/install/${app}`, '/opt/app', '--bind', '/tmp/data', '/data',
      '--chdir', '/data', '/opt/app/server'], {stdio: ['ignore', 'pipe', 'inherit', 'pipe']});
  const exit = once(child, 'close');
  const timer = setTimeout(() => child.kill('SIGKILL'), 90000);
  try {
    let pid = child.pid;
    if (!development) {
      let info = '';
      for await (const chunk of child.stdio[3]) info += chunk;
      pid = JSON.parse(info)['child-pid'];
      assert(Number.isInteger(pid) && pid > 1);
    }
    const lines = createInterface({input: child.stdout})[Symbol.asyncIterator]();
    for (;;) {
      const {done, value} = await lines.next();
      assert(!done, 'Server exited during startup');
      if (value === `Fieldnotes ${base}/`) break;
    }
    assert.equal((await (await fetch(base + '/health')).json()).status, 'ok');
    const pages = await run();
    assert.deepEqual(errors, []);
    // Stop with live streams, before closing the browser contexts.
    assert.equal((await (await fetch(base + '/health')).json()).sse_admitted, pages.length);
    process.kill(pid, 'SIGTERM');
    clearTimeout(timer);
    const deadline = setTimeout(() => child.kill('SIGKILL'), 10000);
    const result = await exit;
    clearTimeout(deadline);
    assert.deepEqual(result, [0, null]);
    await Promise.all(pages.map(p => p.context().close()));
    console.log(`PASS ${app} ${development ? 'development' : 'packaged'} and SIGTERM`);
  } finally {
    clearTimeout(timer);
    if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  }
}

async function test() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'});
  async function open() {
    const p = await browser.newPage();
    p.setDefaultTimeout(8000);
    p.on('pageerror', e => errors.push(e.message));
    const sync = p.waitForEvent('console', {predicate: m => m.text() === 'Fluxion SSE: synchronized initial'});
    const css = p.waitForResponse(r => r.url().endsWith('/static/site.css') && r.ok());
    await p.goto(base);
    await Promise.all([sync, css]);
    return p;
  }
  try {
    for (const dev of [true, false]) await server('tally', dev, async () => {
      const [a, b] = await Promise.all([open(), open()]);
      await a.getByText('Add one').click();
      await a.locator('output').getByText('1', {exact: true}).waitFor();
      assert.equal(await b.locator('output').innerText(), '0');
      return [a, b];
    });
    const title = 'Review <draft> & ship';
    await server('board', true, async () => {
      const [a, b] = await Promise.all([open(), open()]);
      await b.locator('input').fill('my unsent note');
      await a.locator('input').fill('   ');
      await a.getByText('Add task').click();
      await a.locator('#notice').getByText(/Enter a title/).waitFor();
      await a.locator('input').fill(title);
      await a.getByText('Add task').click();
      await b.getByText(title, {exact: true}).waitFor();
      await b.locator('#summary').getByText('1 open / 1 total').waitFor();
      assert.equal(await b.locator('input').inputValue(), 'my unsent note');
      return [a, b];
    });
    await server('board', false, async () => {
      const [a, b] = await Promise.all([open(), open()]);
      await a.getByText(title, {exact: true}).waitFor();
      await b.locator('input').fill('still typing');
      await b.evaluate(() => FLUXIONEVENTSOURCE.close());
      await a.getByText('Finish').click();
      await a.getByText('Reopen').waitFor();
      await b.getByText('Finish').click();
      await b.locator('#notice').getByText(/changed elsewhere/).waitFor();
      const sync = b.waitForEvent('console', {predicate: m => m.text() === 'Fluxion SSE: synchronized gap'});
      await b.evaluate(() => fluxionReconnect());
      await sync;
      await b.getByText('Reopen').waitFor();
      await b.locator('#summary').getByText('0 open / 1 total').waitFor();
      assert.equal(await b.locator('input').inputValue(), 'still typing');
      await b.getByText('Reopen').click();
      await a.getByText('Finish').waitFor();
      return [a, b];
    });
    await server('board', false, async () => {
      const p = await open();
      await p.getByText(title, {exact: true}).waitFor();
      await p.getByText('Finish').waitFor();
      return [p];
    });
    const db = new DatabaseSync('/tmp/data/tasks.db', {readOnly: true});
    assert.deepEqual(db.prepare('SELECT title, done, revision FROM tasks').all().map(Object.values),
      [[title, 0, 2]]);
    db.close();
    console.log('PASS durable commands, stale edit rejection, draft recovery and restart');
  } finally {
    await browser.close();
  }
}

test().catch(e => { console.error(e, errors); process.exitCode = 1; });
