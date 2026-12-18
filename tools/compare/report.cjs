// Summarise only complete, matched trials. No interpolation or outlier removal.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const file = process.argv[2] || path.join(__dirname, 'baseline.jsonl');
const trials = fs.readFileSync(file, 'utf8').trim().split('\n').map(line => JSON.parse(line));
const stacks = [...new Set(trials.map(t => t.stack))];
const levels = [...new Set(trials.map(t => t.viewers))];
const rounds = Math.max(...trials.map(t => t.round));
const percentile = (values, pct) => {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.ceil(pct / 100 * values.length) - 1];
};
const summary = values => [50, 95, 99].map(p => percentile(values, p).toFixed(1)).join(' / ');
const mean = values => values.reduce((a, b) => a + b) / values.length;

for (const trial of trials) {
  assert.deepEqual(trial.errors, []);
  for (const key of ['samples', 'warmup', 'browser', 'node', 'playwright', 'kernel', 'cpu']) {
    assert.equal(trial[key], trials[0][key], `Unmatched ${key}`);
  }
  assert.equal(trial.samples, trial.rows.length);
  trial.rows.forEach((row, index) => {
    const step = index + trial.warmup;
    assert.equal(row.revision, step + 1);
    assert.equal(row.actor, step % trial.viewers);
    assert.equal(row.task, (5 * step + 3) % 12 + 1);
    assert.equal(row.dom.length, trial.viewers);
    assert.equal(row.frame.length, trial.viewers);
    assert(row.dom.every((n, i) => Number.isFinite(n) && n >= 0 &&
      Number.isFinite(row.frame[i]) && row.frame[i] >= n));
  });
}

const table = (...cells) => console.log(`| ${cells.join(' | ')} |`);
table('Viewers', 'Stack', 'Author DOM ms', 'Last DOM ms', 'Last frame ms', 'Bytes/edit',
  'CPU ms/edit', 'RSS MiB', 'Threads', 'Rejoin ms');
table(...Array(10).fill('---'));
for (const n of levels) {
  for (const stack of stacks) {
    const group = trials.filter(t => t.viewers === n && t.stack === stack);
    assert.deepEqual(group.map(t => t.round).sort((a, b) => a - b),
      Array.from({length: rounds}, (_, i) => i + 1), `Missing or duplicate ${stack}/${n} trial`);
    const rows = group.flatMap(t => t.rows);
    table(n, stack, summary(rows.map(r => r.dom[0])), summary(rows.map(r => Math.max(...r.dom))),
      summary(rows.map(r => Math.max(...r.frame))), Math.round(mean(group.map(t => t.bytes / t.samples))),
      mean(group.map(t => t.cpuMs / t.samples)).toFixed(2), mean(group.map(t => t.rssKiB / 1024)).toFixed(1),
      mean(group.map(t => t.threads)).toFixed(1), Math.round(mean(group.map(t => t.rejoinMs))));
  }
}
console.log(`\n${trials.length} trials, ${trials.reduce((n, t) => n + t.samples, 0)} measured edits, ` +
  `${trials.reduce((n, t) => n + t.samples * t.viewers, 0)} viewer observations.`);

if (trials.some(t => t.profile)) {
  const variants = ['development', 'prebuilt', 'core', 'executable', 'compressed', 'clean'];
  assert.equal(levels.length, 1);
  assert.equal(trials.length, rounds * variants.length);
  for (const [i, t] of trials.entries()) {
    assert.equal(t.round, Math.floor(i / variants.length) + 1);
    assert.equal(t.stack, variants[(i + t.round - 1) % variants.length]);
    assert.equal(t.runtime, trials[0].runtime);
    const p = t.profile;
    assert.equal(p.assetBytes, trials[0].profile.assetBytes);
    assert(p.assetBytes > 0 && p.readyMs > 0 && p.healthMs >= p.readyMs && p.firstPageMs > 0);
    assert(p.collected.heap > 0);
    if (['development', 'prebuilt'].includes(t.stack)) assert.equal(p.imageBytes, null);
    else assert(p.imageBytes > 0);
    for (const s of [p.initial, p.active, p.collected])
      assert(s.rssKiB >= s.pssKiB && s.pssKiB >= s.privateKiB && s.privateKiB > 0);
  }
  console.log(`\nMedians, ${rounds} round${rounds === 1 ? '' : 's'}, ${trials[0].profile.assetBytes} JS bytes. ` +
    'Memory in MiB: initial / active / collected.');
  table('Variant', 'Image MiB', 'Ready ms', 'Health ms', 'First HTML ms', 'RSS', 'PSS', 'Private', 'Heap after GC');
  table(...Array(9).fill('---'));
  for (const name of variants) {
    const profiles = trials.filter(t => t.stack === name).map(t => t.profile);
    const median = fn => {
      const xs = profiles.map(fn).sort((a, b) => a - b);
      return mean([xs[Math.floor((rounds - 1) / 2)], xs[Math.floor(rounds / 2)]]).toFixed(1);
    };
    const memory = key => ['initial', 'active', 'collected']
      .map(stage => median(p => p[stage][key] / 1024)).join(' / ');
    const size = profiles[0].imageBytes;
    assert(profiles.every(p => p.imageBytes === size));
    table(name, size ? (size / 2 ** 20).toFixed(2) : '-', median(p => p.readyMs),
      median(p => p.healthMs), median(p => p.firstPageMs), memory('rssKiB'), memory('pssKiB'),
      memory('privateKiB'), median(p => p.collected.heap / 2 ** 20));
  }
}
