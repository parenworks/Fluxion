// Linux + SBCL. Invoked inside the private network created by benchmark-http.
const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const {once} = require('node:events');
const fs = require('node:fs');
const http = process.env.FX_CADDY ? require('node:https') : require('node:http');
const os = require('node:os');
const {createHistogram, performance} = require('node:perf_hooks');
const {createInterface} = require('node:readline');
const {setTimeout: sleep} = require('node:timers/promises');
const {Worker, isMainThread, parentPort, workerData} = require('node:worker_threads');

const {FX_SERVER: server, FX_SCOPE: scope} = process.env;
const levels = (process.env.LEVELS || '1,8,32,64').split(',').map(Number);
const seconds = Number(process.env.WINDOW || 5);
const soak = Number(process.env.SOAK || 0);
const waves = Number(process.env.WAVES || 3);
const drivers = Number(process.env.DRIVERS || 4);
const rates = process.env.FX_RATES ? process.env.FX_RATES.split(',').map(Number) : [];
assert(rates.every(n => Number.isSafeInteger(n) && n > 0));
if (rates.length) assert(Math.max(...levels) % drivers === 0, 'Use equal-sized rate driver shards');
assert(Number.isInteger(drivers) && drivers > 0);
assert(levels.every(n => Number.isInteger(n) && n > 0));
assert(Number.isInteger(seconds) && seconds > 0 && Number.isInteger(soak) && soak >= 0);
assert(Number.isInteger(waves) && waves > 0);
const now = () => performance.now();
const round = x => Number(x.toFixed(3));
const log = (phase, fields) => console.log(JSON.stringify({server, scope, phase, ...fields}));
const started = now();
let child, lines;

async function control(command) {
  if (command) child.stdin.write(command + '\n');
  for (;;) {
    const {value, done} = await lines.next();
    assert(!done, 'fixture exited unexpectedly');
    if (!value.startsWith('BENCH ')) continue;
    const [, pid, cpu, gc, allocated, heap, sessions, streams, writers, streamWorkers] = value.split(' ').map(Number);
    return {pid, cpu, gc, allocated, heap, sessions, streams, writers, streamWorkers};
  }
}

async function sample(command = 'sample') {
  const stats = await control(command);
  const dir = `/proc/${stats.pid}`;
  const status = fs.readFileSync(`${dir}/status`, 'utf8');
  const memory = fs.readFileSync(`${dir}/smaps_rollup`, 'utf8');
  return {...stats, rssKiB: Number(memory.match(/Rss:\s+(\d+)/)[1]),
    pssKiB: Number(memory.match(/^Pss:\s+(\d+)/m)[1]),
    privateKiB: Number(memory.match(/Private_Clean:\s+(\d+)/)[1]) +
                Number(memory.match(/Private_Dirty:\s+(\d+)/)[1]),
    threads: Number(status.match(/Threads:\s+(\d+)/)[1]),
    fds: fs.readdirSync(`${dir}/fd`).length, driver: process.cpuUsage(), at: now()};
}

function resources({heap, sessions, streams, writers, streamWorkers, rssKiB, pssKiB, privateKiB, threads, fds}) {
  return {heap, sessions, streams, writers, streamWorkers, rssKiB, pssKiB, privateKiB, threads, fds};
}

function costs(a, b) {
  const elapsed = b.at - a.at;
  const driver = b.driver.user + b.driver.system - a.driver.user - a.driver.system;
  return {cpuPct: round((b.cpu - a.cpu) / (elapsed * 10)), driverPct: round(driver / (elapsed * 10)),
    gcMs: round((b.gc - a.gc) / 1000), allocated: b.allocated - a.allocated, ...resources(b)};
}

function record(hist, start) {
  hist.record(Math.max(1, Math.round((now() - start) * 1e6)));
}

function summary(hist, ms) {
  assert(hist.count > 0);
  const percentile = n => round(hist.percentile(n) / 1e6);
  return {count: hist.count, ms: round(ms), perSec: round(hist.count * 1000 / ms),
    p50: percentile(50), p95: percentile(95), p99: percentile(99), max: round(hist.max / 1e6)};
}

const endpoint = process.env.FX_CADDY
  ? {host: '127.0.0.1', port: 24443, ca: fs.readFileSync('/tmp/test.crt')}
  : {host: '127.0.0.1', port: 24002};
function request(user, path) {
  const post = path === '/action/meter/advance';
  const headers = user.cookie ? {cookie: user.cookie} : {};
  if (post) Object.assign(headers, {'Content-Type': 'application/json', 'X-CSRF-Token': user.csrf});
  return new Promise((resolve, reject) => {
    const req = http.request({...endpoint, path, agent: user.agent, headers, method: post ? 'POST' : 'GET'},
      res => {
        let body = '';
        res.setEncoding('utf8');
        res.on('error', reject);
        res.on('data', chunk => { body += chunk; });
        res.on('end', () => {
          if (res.statusCode !== 200) return reject(new Error(`${path}: HTTP ${res.statusCode}`));
          resolve({body, headers: res.headers});
        });
      });
    req.setTimeout(10000, () => req.destroy(new Error(`timeout: ${path}`)));
    req.on('error', reject);
    req.end(post ? '{}' : undefined);
  });
}

async function join(hist) {
  const user = {agent: false, count: 0, cursor: '', board: 0};
  const start = now();
  const {body, headers} = await request(user, '/join');
  user.cookie = headers['set-cookie'][0].split(';')[0];
  [user.id, user.csrf] = body.split(':');
  assert(user.csrf && /^\d+$/.test(user.id));
  record(hist, start);
  return user;
}

function event(block, expected) {
  const [type, data] = block.split('\n');
  assert.equal(type, `event: fluxion-${expected}`);
  assert(data.startsWith('data: '));
  return JSON.parse(data.slice(6));
}

async function checkedRequest(user, action, hist) {
  const start = now();
  const {body} = await request(user, action ? '/action/meter/advance' : '/meter');
  let html = body;
  if (action) {
    assert(body.indexOf('\n\n') === body.length - 2, 'expected one action event');
    const patch = event(body, 'patch');
    assert.equal(patch.selector, '#meter');
    html = patch.fragment;
    user.count++;
  }
  assert.equal(html, `<div id="meter">${user.id}:${user.count}:${32 * (user.count + 1)}</div>`);
  record(hist, start);
}

async function httpLoop(user, action, until, hist) {
  while (now() < until) await checkedRequest(user, action, hist);
}

async function pacedActions(rate, start) {
  const latency = createHistogram(), scheduled = createHistogram();
  const interval = 1000 * drivers / rate;
  let busy = 0, late = 0;
  // Workers own interleaved session indices. Never issue an overlapping
  // action for one session or accumulate a backlog of unsent requests.
  for (let slot = workerData[0].index; slot < seconds * rate; slot += drivers) {
    const due = start + 1000 * slot / rate;
    while (now() < due) await sleep(due - now());
    if (now() >= Math.min(start + seconds * 1000, due + workerData.length * interval)) {
      late++;
      continue;
    }
    const user = workerData[Math.floor(slot / drivers) % workerData.length];
    if (user.pending) {
      busy++;
      continue;
    }
    user.pending = checkedRequest(user, true, latency).then(() => {
      record(scheduled, due);
      user.pending = null;
    });
  }
  await Promise.all(workerData.map(u => u.pending));
  return {latency, scheduled, busy, late};
}

// HTTP workers retain their own sockets and expected counts across windows.
// Keep parsing streams on the main thread even during saturated action traffic.
if (!isMainThread) {
  for (const user of workerData) user.agent = new http.Agent({keepAlive: true, maxSockets: 1});
  parentPort.on('message', async ({action, until, active, rate, start}) => {
    if (rate) return parentPort.postMessage(await pacedActions(rate, start));
    const hist = createHistogram();
    if (until) {
      await Promise.all(workerData.filter(u => u.index < active).map(u => httpLoop(u, action, until, hist)));
    } else {
      for (const u of workerData) u.agent.destroy();
    }
    parentPort.postMessage(hist);
  });
}

async function rateWindow(workers, rate, users) {
  const a = await sample();
  const start = now() + 50;
  const parts = await Promise.all(workers.map(async worker => {
    worker.postMessage({rate, start});
    return (await once(worker, 'message'))[0];
  }));
  const elapsed = Math.max(seconds * 1000, now() - start);
  const latency = createHistogram(), scheduled = createHistogram();
  let busy = 0, late = 0;
  for (const part of parts) {
    latency.add(part.latency);
    scheduled.add(part.scheduled);
    busy += part.busy;
    late += part.late;
  }
  assert.equal(latency.count, scheduled.count);
  assert.equal(latency.count + busy + late, seconds * rate);
  const b = await sample();
  assert.equal(b.streams, users.length);
  log('rate', {rate, offered: seconds * rate, busy, late, sent: summary(latency, elapsed),
    fromSchedule: summary(scheduled, elapsed), ...costs(a, b)});
  await publish(users, createHistogram());
}

async function drive(workers, action, until, active = Infinity) {
  const hist = createHistogram();
  const parts = await Promise.all(workers.map(async worker => {
    worker.postMessage({action, until, active});
    return (await once(worker, 'message'))[0];
  }));
  for (const part of parts) hist.add(part);
  return hist;
}

async function httpWindow(workers, action, ms, phase) {
  const a = await sample();
  const start = now();
  const hist = await drive(workers, action, start + ms);
  const result = summary(hist, now() - start);
  const b = await sample();
  if (phase) log(phase, {...result, ...costs(a, b)});
}

// Read complete SSE records, independent of how TCP or Clack chunks them.
async function* blocks(res) {
  let pending = '';
  res.setEncoding('utf8');
  for await (const chunk of res) {
    pending += chunk;
    for (let end; (end = pending.indexOf('\n\n')) >= 0;) {
      const block = pending.slice(0, end);
      pending = pending.slice(end + 2);
      if (!block.startsWith(':')) yield block;
    }
  }
  throw new Error('unexpected end of SSE stream');
}

async function next(user, type) {
  return event((await user.events.next()).value, type);
}

function checkBoard(user, patch) {
  assert.equal(patch.selector, '#board');
  assert.equal(patch.fragment, `<div id="board">${user.id}:${user.board}</div>`);
}

function streamRequest(user) {
  return new Promise((resolve, reject) => {
    const req = http.get({...endpoint, agent: false, headers: {cookie: user.cookie},
      path: `/sse?sync=1&since=${user.cursor}`}, resolve);
    req.setTimeout(15000, () => req.destroy(new Error('SSE read timeout')));
    req.on('error', reject);
  });
}

async function openStream(user, hist, start) {
  const res = await streamRequest(user);
  assert.equal(res.statusCode, 200);
  user.stream = res;
  user.events = blocks(res);
  const sync = await next(user, 'sync');
  assert.equal(sync.reason, user.cursor === '' ? 'initial' : 'gap');
  assert.equal(sync.patches.length, 1);
  checkBoard(user, sync.patches[0]);
  user.cursor = sync.revision;
  record(hist, start);
}

async function health() {
  const response = await request({agent: false}, '/health');
  const state = JSON.parse(response.body);
  assert.equal(state.status, 'ok');
  return state;
}

async function checkAdmission(users, workers) {
  const state = await health();
  assert.equal(state.sse_limit, users.length);
  assert.equal(state.sse_admitted, users.length);
  assert.equal(state.sse_available, 0);
  const extra = await join(createHistogram());
  const denied = await streamRequest(extra);
  assert.equal(denied.statusCode, 503);
  assert.equal(denied.headers['retry-after'], '1');
  let reason = '';
  for await (const chunk of denied) reason += chunk;
  assert.equal(reason, 'Fluxion stream capacity reached');
  // Use the same worker and counter history as in the timed action windows.
  const actions = await drive(workers, true, now() + 300, 1);
  assert(actions.count > 0);
  const full = await health();
  assert.equal(full.sse_rejected, state.sse_rejected + 1);
  assert.equal(full.sse_peak, users.length);
  assert.equal(full.sse_admitted, users.length);
  log('admission', {status: denied.statusCode, actions: actions.count,
    admitted: full.sse_admitted, rejected: full.sse_rejected, available: full.sse_available});
}

async function waitForHealth(predicate, message, timeout = 10000) {
  const until = now() + timeout;
  do {
    const state = await health();
    if (predicate(state)) return state;
    await sleep(50);
  } while (now() < until);
  throw new Error(message);
}

async function fragmentProbe(user) {
  const size = 8 * 1024 * 1024;
  for (let trial = 1; trial <= 3; trial++) {
    for (const kind of ['stall', 'mixed']) {
      const expected = kind === 'stall' ? 'x'.repeat(size) :
        ('<b class="row">'.padEnd(30, 'x') + '\n\u03bb').padEnd(1024, 'x').repeat(size / 1024);
      const a = await sample('collect');
      await control(`${kind} ${user.id}`);
      const patch = await next(user, 'patch');
      assert(patch.selector === '#slow' && patch.fragment === expected);
      const {revision} = await next(user, 'cursor');
      assert(revision > user.cursor);
      user.cursor = revision;
      const b = await sample();
      log('fragment', {round: trial, kind, chars: size, ms: round(b.at - a.at),
        rssBeforeKiB: a.rssKiB, ...costs(a, b)});
    }
  }
}

async function slowReader([slow, ...peers]) {
  assert(server === 'woo' && peers.length > 0, 'slow reader requires Woo and at least two clients');
  const start = await health();
  // The async iterator stops pulling until next() is called. Fill the
  // transport first, then overrun the bounded queue behind that write.
  await control(`stall ${slow.id}`);
  await waitForHealth(s => s.sse_write_stalls > start.sse_write_stalls, 'no partial write');
  await control(`overflow ${slow.id}`);
  const peersHist = createHistogram();
  await publish(peers, peersHist);
  slow.board++;
  const stalled = await health();
  assert.equal(stalled.sse_overflows, start.sse_overflows + 1);
  const large = await next(slow, 'patch');
  assert.equal(large.selector, '#slow');
  assert.equal(large.fragment.length, 8 * 1024 * 1024);
  await next(slow, 'cursor');
  const sync = await next(slow, 'sync');
  assert.equal(sync.reason, 'overflow');
  checkBoard(slow, sync.patches[0]);
  slow.cursor = sync.revision;
  await publish([slow, ...peers], createHistogram());

  // A permanently paused client must surrender its slot without needing
  // to read. Disable the driver's own timeout to exercise the server timer.
  slow.stream.socket.setTimeout(0);
  await control(`stall ${slow.id}`);
  const begin = now();
  const end = await waitForHealth(s => s.sse_write_timeouts > start.sse_write_timeouts,
    'stalled socket not released', 25000);
  assert.equal(end.sse_admitted, peers.length);
  await publish(peers, peersHist);
  log('slow-reader', {peers: peers.length, deliveries: peersHist.count,
    recovery: sync.reason, timeoutMs: round(now() - begin), admitted: end.sse_admitted});
}

async function publish(users, hist) {
  const start = now();
  child.stdin.write('publish\n');
  await Promise.all(users.map(async user => {
    user.board++;
    checkBoard(user, await next(user, 'patch'));
    const cursor = await next(user, 'cursor');
    assert(cursor.revision > user.cursor);
    user.cursor = cursor.revision;
    record(hist, start);
  }));
}

async function traffic(users, ms, phase, workers, offset) {
  const deliveries = createHistogram();
  const active = workers ? Math.min(users.length, 8) : 0;
  const a = await sample();
  const start = now(), until = start + ms;
  async function fanout() {
    while (now() < until) {
      const tick = now();
      await publish(users, deliveries);
      if (active) await sleep(Math.max(0, Math.min(100, until - tick) - (now() - tick)));
    }
  }
  const [, actions] = await Promise.all([fanout(), workers && drive(workers, true, until, active)]);
  const elapsed = now() - start;
  const b = await sample();
  assert.equal(b.streams, users.length);
  log(phase, {...costs(a, b), deliveries: summary(deliveries, elapsed),
    ...(active && {active, offset, actions: summary(actions, elapsed)})});
}

async function streams(users, workers, baseline) {
  const hist = createHistogram();
  const start = now();
  await Promise.all(users.map(u => openStream(u, hist, start)));
  const opened = summary(hist, now() - start);
  const idle = await sample('collect');
  assert.equal(idle.streams, users.length);
  if (server === 'woo') {
    assert.equal(idle.writers, 0);
    assert.equal(idle.streamWorkers, Number(process.env.FX_STREAM_WORKERS || 2));
    assert.equal(idle.threads, baseline.threads);
  }
  log('open', {...opened, ...resources(idle), before: resources(baseline),
    rssKiBPerStream: round((idle.rssKiB - baseline.rssKiB) / users.length)});
  if (users.length === Math.max(...levels)) {
    await sleep(5500);
    const held = await sample();
    assert.equal(held.streams, users.length);
    log('idle', {ms: round(held.at - idle.at), ...costs(idle, held)});
  }
  await publish(users, createHistogram());
  await traffic(users, seconds * 1000, 'broadcast');
  for (let wave = 1; wave <= waves; wave++) {
    for (const u of users) u.stream.destroy();
    // An update between connections must be visible in the replacement snapshot.
    child.stdin.write('publish\n');
    await control('sample');
    for (const u of users) u.board++;
    const sync = createHistogram();
    const begin = now();
    await Promise.all(users.map(u => openStream(u, sync, begin)));
    const result = summary(sync, now() - begin);
    await publish(users, createHistogram());
    assert.equal((await health()).sse_admitted, users.length);
    log('reconnect', {wave, ...result, ...resources(await sample())});
  }
  if (users.length === Math.max(...levels)) {
    // Keep the slow-reader socket cold: repeated large reads can grow the
    // kernel receive window enough to absorb the entire stall fixture.
    if (process.env.FX_FRAGMENT_PROBE === '1') await fragmentProbe(users.at(-1));
    for (const rate of rates) await rateWindow(workers, rate, users);
    if (soak) log('soak-start', resources(await sample('collect')));
    for (let t = 0; t < soak; t += 10) {
      await traffic(users, Math.min(10, soak - t) * 1000, 'sustained', workers, t);
    }
    if (soak) log('soak-end', resources(await sample('collect')));
  }
  // The refusal probe creates one extra session, so keep it out of timed waves.
  if (users.length === Number(process.env.FX_MAX_STREAMS)) await checkAdmission(users, workers);
  if (process.env.FX_SLOW_READER === '1') await slowReader(users);
  const end = now();
  for (const u of users) u.stream.destroy();
  await drive(workers, false, 0);
  let after;
  do {
    await sleep(100);
    after = await sample();
    assert(now() - end < 16000, 'streams or workers did not drain');
  } while (after.streams || after.writers || after.threads > baseline.threads || after.fds > baseline.fds);
  const drainMs = round(now() - end);
  const drained = await health();
  assert.equal(drained.sse_admitted, 0);
  if ('sse_limit' in drained) assert.equal(drained.sse_available, drained.sse_limit);
  await control('reap');
  const reaped = await sample('collect');
  assert.equal(reaped.sessions, 0);
  log('drained', {users: users.length, drainMs, beforeReap: resources(after), ...resources(reaped)});
}

async function run() {
  child = spawn(process.argv[2], process.argv.slice(3), {stdio: ['pipe', 'pipe', 'inherit']});
  const exit = once(child, 'close');
  lines = createInterface({input: child.stdout})[Symbol.asyncIterator]();
  await control(null);
  // Clack's listener can still be starting when START returns.
  let capacity;
  for (;;) {
    try {
      const {sse_limit, listen_backlog, max_thread_count, max_accept_count,
        woo_stream_workers, woo_http_workers} = await health();
      capacity = {sse_limit, listen_backlog, max_thread_count, max_accept_count,
        woo_stream_workers, woo_http_workers};
      break;
    } catch (error) {
      const starting = error.code === 'ECONNREFUSED' ||
        (process.env.FX_CADDY && error.message === '/health: HTTP 502');
      if (!starting || now() - started > 90000) throw error;
      await sleep(25);
    }
  }
  const ready = await sample('collect');
  log('ready', {startupMs: round(now() - started), ...resources(ready), levels, seconds, waves, soak, drivers, rates, capacity,
    transport: process.env.FX_CADDY ? 'caddy-https' : 'direct',
    cpu: os.cpus()[0].model, linux: os.release(), node: process.version});
  for (const n of levels) {
    const empty = await sample('collect');
    const joins = createHistogram();
    const start = now();
    const users = await Promise.all(Array.from({length: n}, async (_, index) => ({...await join(joins), index})));
    assert.equal(new Set(users.map(u => u.id)).size, n);
    log('join', {users: n, ...summary(joins, now() - start)});
    const workers = Array.from({length: Math.min(n, drivers)}, (_, i) =>
      new Worker(__filename, {workerData: users.filter(u => u.index % drivers === i)}));
    await Promise.all(workers.map(w => once(w, 'online')));
    for (const action of [false, true]) {
      await httpWindow(workers, action, 500);
      await httpWindow(workers, action, seconds * 1000, action ? 'action' : 'get');
    }
    // Release HTTP sockets before measuring incremental stream resources.
    await drive(workers, false, 0);
    await sleep(process.env.FX_CADDY ? 500 : 200);
    const mounted = await sample('collect');
    assert.equal(mounted.sessions, n);
    log('mounted', {...resources(mounted), heapBytesPerSession: round((mounted.heap - empty.heap) / n)});
    await streams(users, workers, mounted);
    await Promise.all(workers.map(w => w.terminate()));
  }
  child.stdin.end();
  assert.equal((await exit)[0], 0);
  log('complete', {errors: 0});
}

if (isMainThread) run().catch(error => {
  log('failed', {errors: 1, message: error.message});
  console.error(error);
  process.exit(1);
});
