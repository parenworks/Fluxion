// Check complete matched profiles and summarise per-round/per-cycle deltas.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = file => fs.readFileSync(file, 'utf8').trim().split('\n').map(line => JSON.parse(line));
const median = xs => {
  const sorted = xs.slice().sort((a, b) => a - b);
  const i = Math.floor(sorted.length / 2);
  assert(i >= 0 && sorted.length && sorted.every(Number.isFinite));
  return (sorted[i] + sorted[sorted.length - 1 - i]) / 2;
};
const stages = ['sbcl', 'asdf', 'fluxion/lattice', 'spinneret', 'fluxion/core', 'clack',
  'ironclad/core', 'fluxion/web', 'fluxion/woo', 'fluxion/db-sqlite', 'fluxion/client', 'application'];
const cohorts = {empty: 512, fanout: 256, rows12: 256, rows1000: 64, fresh1000: 64};

function profile(file) {
  const data = read(file);
  const metrics = new Map();
  function record(key, values) {
    if (!metrics.has(key)) metrics.set(key, values.map(() => []));
    values.forEach((v, i) => metrics.get(key)[i].push(v));
  }
  let index = 0;
  const rounds = data.at(-1).round;
  assert(Number.isInteger(rounds) && rounds > 0);
  for (let round = 1; round <= rounds; round++) {
    function take(name, phase, cycle, units) {
      const row = data[index++];
      assert.deepEqual([row.sbcl, row.round, row.name, row.phase, row.cycle, row.units],
        [data[0].sbcl, round, name, phase, cycle, units]);
      return row;
    }
    for (const name of stages) {
      const {before, after, allocated} = take(name, 'load', 0, 1);
      record(name, [before[1] / 1024, after[1] / 1024, after[2] / 1024, after[3] / 1024,
        after[0] / 2 ** 20, allocated / 2 ** 20]);
    }
    for (const [name, count] of Object.entries(cohorts)) {
      const empty = take(name, 'empty', 0, 1).after[0];
      let baseline = empty;
      for (let cycle = 1; cycle <= 3; cycle++) {
        const phases = ['mount'];
        if (name !== 'empty') phases.push('edit');
        if (name !== 'empty' && name !== 'fanout') phases.push('rotate');
        for (const phase of phases) {
          const units = phase === 'mount' ? count : count * 20;
          const row = take(name, phase, cycle, units);
          record(`${name}/${phase}`, [(row.after[0] - baseline) / count,
            row.allocated / units, row.cpuUs / units]);
        }
        baseline = take(name, 'reap', cycle, count).after[0];
        record(`${name}/residual`, [baseline - empty]);
      }
    }
  }
  assert.equal(index, data.length);
  console.log(`${file}: SBCL ${data[0].sbcl}, ${rounds} rounds`);
  return {version: data[0].sbcl, rounds, metrics};
}

const args = process.argv.slice(2);
const files = ['before', 'after', 'streams'].map((name, i) =>
  args[i] || path.join(__dirname, `memory-${name}.jsonl`));
const a = profile(files[0]), b = profile(files[1]);
assert.equal(a.version, b.version);
assert.equal(a.rounds, b.rounds);
console.log('Medians: before -> after');
console.log('Stages (MiB): RSS pre/post GC, PSS post, private post, heap post, allocated');
console.log('Cohorts: retained B/session, allocated B/unit, CPU us/unit; residual B/whole cohort');
for (const [name, values] of a.metrics) {
  const fmt = columns => columns.map(xs => median(xs).toFixed(2)).join(' ');
  console.log(`${name}: ${fmt(values)} -> ${fmt(b.metrics.get(name))}`);
}

const streams = read(files[2]);
for (const server of ['woo', 'hunchentoot']) {
  const rows = streams.filter(r => r.server === server);
  assert.equal(rows.at(-1).phase, 'complete');
  assert(rows.every(r => !r.errors && r.scope === 'session'));
  const phases = phase => rows.filter(r => r.phase === phase && (r.users ?? r.sessions) === 64);
  const open = phases('open'), drained = phases('drained');
  assert.equal(open.length, 3);
  assert.equal(drained.length, 3);
  assert.equal(phases('reconnect').length, 6);
  assert(drained.every(r => !r.sessions && !r.streams && !r.writers));
  const kib = f => (median(open.map(f)) / 64 / 1024).toFixed(2);
  console.log(`${server}: heap ${kib(r => r.heap - r.before.heap)} KiB/stream, ` +
    `post-reap heap (B) ${drained.map(r => r.heap).join(', ')}, ` +
    `threads ${drained.map(r => r.threads)}, fds ${drained.map(r => r.fds)}`);
}
