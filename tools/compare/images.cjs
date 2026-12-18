// Linux/SBCL profiling support for the shared Chromium board driver.
const assert = require('node:assert/strict');
const {spawn} = require('node:child_process');
const fs = require('node:fs');
const {setTimeout: sleep} = require('node:timers/promises');

const asset = '/tmp/images/fluxion.js';
const packaged = name => name && !['development', 'prebuilt'].includes(name);
const database = name => packaged(name) ? '/tmp/data/tasks.db' : '/tmp/tasks.db';
const elapsed = start => Number((performance.now() - start).toFixed(3));

function prepare(name) {
  if (packaged(name)) fs.mkdirSync('/tmp/data');
  if (name === 'prebuilt') {
    fs.mkdirSync('/tmp/static');
    fs.copyFileSync(asset, '/tmp/static/fluxion.js');
  }
}

function launch(name) {
  assert(['core', 'executable', 'compressed', 'clean'].includes(name));
  // No bind of /, checkout, HOME, compiler cache or Quicklisp. Only the
  // driver sees the host PID; the board runs as PID 1 on the same loopback.
  const args = ['--die-with-parent', '--unshare-pid', '--as-pid-1', '--info-fd', '3',
    '--clearenv', '--setenv', 'HOME', '/tmp', '--setenv', 'FX_BOARD_MODE', 'compact',
    '--setenv', 'FX_TASKS', process.env.FX_TASKS || '12',
    '--ro-bind', '/usr/lib', '/usr/lib', '--symlink', 'usr/lib', '/lib',
    '--symlink', 'usr/lib', '/lib64', '--ro-bind-try', '/etc/ld.so.cache', '/etc/ld.so.cache',
    '--dev', '/dev', '--proc', '/proc', '--bind', '/tmp/data', '/tmp',
    '--ro-bind', asset, '/tmp/static/fluxion.js', '--ro-bind', `/tmp/images/${name}`, '/board',
    '--chdir', '/tmp'];
  if (process.env.FX_LIBEV) args.push('--ro-bind', process.env.FX_LIBEV, '/native/libev.so.4',
    '--setenv', 'LD_LIBRARY_PATH', '/native');
  if (name === 'core') args.push('--ro-bind', process.env.FX_SBCL, '/sbcl',
    '/sbcl', '--noinform', '--core', '/board');
  else args.push('/board');
  return spawn('bwrap', args, {stdio: ['pipe', 'pipe', 'inherit', 'pipe']});
}

async function message(lines, name) {
  for (;;) {
    const {done, value} = await lines.next();
    assert(!done, `Board exited before ${name}`);
    if (value.startsWith(`${name} `)) return value.split(' ');
  }
}

async function serverPid(server, reported) {
  if (!server.stdio[3]) return Number(reported);
  assert.equal(reported, '1');
  let info = '';
  for await (const chunk of server.stdio[3]) info += chunk;
  const pid = JSON.parse(info)['child-pid'];
  assert(Number.isInteger(pid) && pid > 1);
  return pid;
}

function memory(pid) {
  const data = fs.readFileSync(`/proc/${pid}/smaps_rollup`, 'utf8');
  const kib = key => Number(data.match(new RegExp(`^${key}:\\s+(\\d+)`, 'm'))[1]);
  return {rssKiB: kib('Rss'), pssKiB: kib('Pss'),
    privateKiB: kib('Private_Clean') + kib('Private_Dirty')};
}

async function ready(name, pid, start, base) {
  const readyMs = elapsed(start);
  const initial = memory(pid);
  // Clack may return before its listener accepts the first connection.
  for (;;) {
    try {
      const res = await fetch(base + 'health', {headers: {Connection: 'close'}});
      assert.equal(res.status, 200);
      await res.json();
      break;
    } catch (error) {
      if (error.cause?.code !== 'ECONNREFUSED' || elapsed(start) > 30000) throw error;
      await sleep(5);
    }
  }
  const healthMs = elapsed(start);
  const assetBytes = fs.statSync(asset).size;
  if (!packaged(name)) assert(fs.readFileSync('/tmp/static/fluxion.js').equals(fs.readFileSync(asset)));
  const imageBytes = packaged(name) ? fs.statSync(`/tmp/images/${name}`).size : null;
  return {readyMs, healthMs, initial, imageBytes, assetBytes};
}

async function verifyPages(pages) {
  const tokens = await Promise.all(pages.map(page =>
    page.locator('meta[name=fluxion-csrf]').getAttribute('content')));
  assert(tokens.every(Boolean) && new Set(tokens).size === pages.length);
  return pages[0].evaluate(() => {
    const nav = performance.getEntriesByType('navigation')[0];
    return Number((nav.responseEnd - nav.requestStart).toFixed(3));
  });
}

async function collect(server, lines, pid, profile, viewers) {
  profile.active = memory(pid);
  server.stdin.write('collect\n');
  const [, heap, sessions, streams] = await message(lines, 'COLLECTED');
  assert.equal(Number(sessions), viewers);
  assert.equal(Number(streams), viewers);
  profile.collected = {...memory(pid), heap: Number(heap)};
}

module.exports = {database, prepare, launch, message, serverPid, ready, verifyPages, collect};
