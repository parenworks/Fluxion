const assert = require('node:assert/strict');
const {spawn, execFileSync} = require('node:child_process');
const {once} = require('node:events');
const fs = require('node:fs');
const os = require('node:os');
const {createInterface} = require('node:readline');
const {DatabaseSync} = require('node:sqlite');
const {setTimeout: sleep} = require('node:timers/promises');
const {chromium} = require('playwright-core');
const images = require('./images.cjs');

const [stack, count, round, ...lisp] = process.argv.slice(2);
const production = stack === 'fluxion-production';
const image = production ? 'executable' : process.env.FX_IMAGE;
const tasks = Number(process.env.FX_TASKS || 12);
assert([12, 100, 1000].includes(tasks));
const viewers = Number(count), warmup = Number(process.env.WARMUP || 15);
const samples = Number(process.env.SAMPLES || 100);
assert([viewers, warmup, samples].every(n => Number.isInteger(n) && n > 0) && viewers >= 2);
const ticks = Number(execFileSync('getconf', ['CLK_TCK']));
const playwright = require('playwright-core/package.json').version;
const read = path => fs.readFileSync(path, 'utf8');
const base = 'http://127.0.0.1:24002/';
const log = fields => console.log(JSON.stringify({stack: production ? stack : image || stack,
  tasks, viewers, round: Number(round), ...fields}));
const ms = n => Number(n.toFixed(3));
const errors = [];
const edits = Array(tasks).fill(0);
// Coprime steps visit every row and spread short samples across the list.
const stride = {12: 5, 100: 37, 1000: 373}[tasks];

function start() {
  if (image && image !== 'development' && image !== 'prebuilt') return images.launch(image);
  let cmd, cwd = process.cwd();
  switch (stack) {
    case 'fluxion': case 'fluxion-targeted': case 'fluxion-compact':
      cmd = [...lisp, '--eval', '(require :asdf)', '--eval', '(push (truename "./") asdf:*central-registry*)',
        '--eval', image === 'prebuilt'
          ? '(mapc (function asdf:load-system) (quote (:fluxion/woo :fluxion/db-sqlite)))'
          : '(mapc (function asdf:load-system) (quote (:fluxion :fluxion/client :fluxion/db-sqlite)))',
        '--load', 'tools/compare/board.lisp', '--eval', image === 'prebuilt'
          ? '(fluxion.compare::run-board)' : '(fluxion.compare::run-board :build-client t)'];
      break;
    case 'liveview':
      cwd = __dirname;
      cmd = ['mix', 'run', '--no-compile', '--no-deps-check', 'live.exs'];
      break;
    case 'htmx': case 'datastar':
      cmd = [process.execPath, 'tools/compare/hypermedia.cjs', stack];
      break;
    default: throw Error(`Unknown stack ${stack}`);
  }
  const mode = stack.startsWith('fluxion-') ? stack.slice('fluxion-'.length) : 'full';
  return spawn(cmd[0], cmd.slice(1), {cwd, stdio: ['pipe', 'pipe', 'inherit'],
    env: {...process.env, FX_BOARD_MODE: mode}});
}

function resources(pid) {
  const stat = read(`/proc/${pid}/stat`).split(' ');
  return {
    time: performance.now(),
    cpuMs: (Number(stat[13]) + Number(stat[14])) * 1000 / ticks,
    rssKiB: Number(read(`/proc/${pid}/smaps_rollup`).match(/Rss:\s+(\d+)/)[1]),
    threads: Number(stat[19]),
    // On private loopback RX already includes both directions. Don't add TX.
    bytes: Number(read('/proc/net/dev').match(/lo:\s+(\d+)/)[1])
  };
}

function expected() {
  const revision = edits.reduce((a, b) => a + b);
  return [`Revision ${revision}: ${edits.filter(n => n % 2 === 0).length} open`,
    ...edits.map((n, i) => `Task ${i + 1}: ${n % 2 ? 'done' : 'open'}`)];
}

async function open(browser) {
  const page = await browser.newPage();
  page.setDefaultTimeout(10000);
  page.on('pageerror', e => errors.push(e.message));
  page.on('response', res => {
    if (res.status() >= 400 && !res.url().endsWith('/favicon.ico')) errors.push(`${res.status()} ${res.url()}`);
  });
  // Install before navigation. All contexts use the browser's time origin
  // plus monotonic performance clock, not Node's Playwright round-trip time.
  await page.addInitScript(() => {
    window.clock = () => performance.timeOrigin + performance.now();
    window.state = () => [...document.querySelectorAll('#board output, #board li')].map(el => el.innerText);
    window.observe = (revision, target) => new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        observer.disconnect();
        reject(Error(`Waiting for revision ${revision}; got ${window.state()}`));
      }, 5000);
      const observer = new MutationObserver(() => {
        const value = document.querySelector('#board output')?.textContent;
        if (!value?.startsWith(`Revision ${revision}:`)) return;
        const dom = window.clock();
        observer.disconnect();
        requestAnimationFrame(() => {
          clearTimeout(timer);
          resolve({dom, frame: window.clock(), state: window.state(), start});
        });
      });
      observer.observe(document.body, {childList: true, subtree: true, characterData: true});
      const button = document.querySelectorAll('button')[target];
      const start = window.clock();
      if (button) button.click();
    });
  });
  const connected = stack === 'liveview' ? null :
    page.waitForResponse(r => r.headers()['content-type']?.startsWith('text/event-stream'));
  await page.goto(base, {waitUntil: 'domcontentloaded'});
  if (connected) await connected;
  else await page.locator('.phx-connected').waitFor();
  assert.equal(await page.locator('button').count(), edits.length);
  assert.deepEqual(await page.evaluate(() => window.state()), expected());
  return page;
}

async function edit(pages, step) {
  const actor = step % pages.length, task = (stride * step + 3) % edits.length;
  edits[task]++;
  const revision = step + 1;
  // Arm every observer before dispatch so the fastest update cannot be missed.
  await Promise.all(pages.map((p, i) => i === actor ? null : p.evaluate(rev => {
    window.pending = window.observe(rev, -1);
  }, revision)));
  const author = await pages[actor].evaluate(([rev, id]) => window.observe(rev, id), [revision, task]);
  const others = await Promise.all(pages.filter((_, i) => i !== actor).map(p => p.evaluate(() => window.pending)));
  const all = [author, ...others];
  const wanted = expected();
  for (const result of all) assert.deepEqual(result.state, wanted);
  assert.deepEqual(errors, []);
  const times = key => all.map(result => ms(result[key] - author.start));
  const dom = times('dom'), frame = times('frame');
  assert(dom.every(n => n >= 0) && frame.every((n, i) => n >= dom[i]));
  return {revision, actor, task: task + 1, dom, frame};
}

async function checkTargets(pages, step) {
  const viewer = pages.at(-1);
  const stale = expected();
  // Drop just the EventSource. Keep the same DOM, session and revision.
  await viewer.evaluate(() => window.FLUXIONEVENTSOURCE.close());
  const connected = pages.slice(0, -1);
  await edit(connected, step);
  await edit(connected, step + 1);
  assert.deepEqual(await viewer.evaluate(() => window.state()), stale);
  const sync = viewer.waitForEvent('console', {
    predicate: msg => msg.text() === 'Fluxion SSE: synchronized gap'
  });
  await viewer.evaluate(() => window.fluxionReconnect());
  await sync;
  assert.deepEqual(await viewer.evaluate(() => window.state()), expected());

  // Inspect real SSE events only outside the timed window.
  await viewer.evaluate(() => {
    window.patches = [];
    window.batches = [];
    window.FLUXIONEVENTSOURCE.addEventListener('fluxion-batch', event => {
      const [revision, ...ops] = JSON.parse(event.data);
      window.batches.push(revision);
      for (const [kind, selector, , mode] of ops) window.patches.push([selector, kind === 'p' && mode]);
    });
    window.FLUXIONEVENTSOURCE.addEventListener('fluxion-patch', event => {
      const {selector, mode} = JSON.parse(event.data);
      window.patches.push([selector, mode]);
    });
  });
  const {task} = await edit(pages, step + 2);
  assert.deepEqual(await viewer.evaluate(() => window.patches),
    [[`#task-${task}`, 'inner'], ['#summary', 'inner']]);
  assert.deepEqual(await viewer.evaluate(() => window.batches),
    production || stack === 'fluxion-compact' ? [await viewer.evaluate(() => window.FLUXIONSSECURSOR)] : []);
}

async function correctness(browser, pages) {
  // Two concurrent writers, then an absent viewer missing two changes.
  await Promise.all([0, 1].map(i => pages[i].evaluate(id => document.querySelectorAll('button')[id].click(), i)));
  edits[0]++;
  edits[1]++;
  await Promise.all(pages.map(async p => {
    await p.waitForFunction(text => window.state()[0] === text, expected()[0], {timeout: 5000});
    assert.deepEqual(await p.evaluate(() => window.state()), expected());
  }));
  await pages.pop().context().close();
  for (let i = 0; i < 2; i++) await edit(pages, warmup + samples + 2 + i);
  const start = performance.now();
  pages.push(await open(browser));
  const rejoinMs = ms(performance.now() - start);
  await edit(pages, warmup + samples + 4);
  if (production || stack === 'fluxion-targeted' || stack === 'fluxion-compact')
    await checkTargets(pages, warmup + samples + 5);
  const db = new DatabaseSync(images.database(image), {readOnly: true});
  assert.deepEqual(db.prepare('SELECT edits FROM tasks ORDER BY id').all().map(row => row.edits), edits);
  db.close();
  return rejoinMs;
}

async function run() {
  if (image) images.prepare(image);
  const started = performance.now();
  const server = start();
  const exit = once(server, 'close');
  let browser;
  const timeout = setTimeout(() => server.kill('SIGKILL'), 120000);
  try {
    const lines = createInterface({input: server.stdout})[Symbol.asyncIterator]();
    const [, reported, runtime] = await images.message(lines, 'READY');
    const pid = image ? await images.serverPid(server, reported) : reported;
    const profile = image && !production ? await images.ready(image, pid, started, base) : undefined;
    browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium',
      env: {...process.env, HOME: '/tmp'}});
    const pages = await Promise.all(Array.from({length: viewers}, () => open(browser)));
    if (profile) profile.firstPageMs = await images.verifyPages(pages);
    for (let i = 0; i < warmup; i++) await edit(pages, i);
    const rows = [], before = resources(pid);
    for (let i = 0; i < samples; i++) {
      // Vary phase against the display refresh instead of always clicking
      // immediately after the preceding animation frame.
      await sleep((i * 7) % 17);
      rows.push(await edit(pages, warmup + i));
    }
    const after = resources(pid);
    if (profile) await images.collect(server, lines, pid, profile, viewers);
    const rejoinMs = await correctness(browser, pages);
    assert.deepEqual(errors, []);
    const version = browser.version();
    if (image) {
      await browser.close();
      browser = null;
      server.stdin.end();
      assert.deepEqual(await exit, [0, null]);
    }
    log({runtime, profile, browser: version, playwright, node: process.version, cpu: os.cpus()[0].model,
      kernel: os.release(), samples, warmup, elapsedMs: ms(after.time - before.time),
      cpuMs: after.cpuMs - before.cpuMs, rssKiB: after.rssKiB, threads: after.threads,
      bytes: after.bytes - before.bytes, rejoinMs, errors, rows});
  } finally {
    clearTimeout(timeout);
    await browser?.close();
    if (server.exitCode === null && server.signalCode === null) {
      server.kill('SIGKILL');
      await exit;
    }
  }
}

run().catch(e => { console.error(e, errors); process.exitCode = 1; });
