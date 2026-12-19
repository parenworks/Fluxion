const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const file = process.argv[2] || path.join(__dirname, 'collections.jsonl');
const trials = fs.readFileSync(file, 'utf8').trim().split('\n').map(line => JSON.parse(line));
const page = Number(process.env.PAGE_SIZE || 0);
const actions = page ? ['filter', 'unfilter', 'edit', 'next', 'previous'] :
  ['insert', 'move', 'edit', 'delete', 'filter', 'sort', 'unfilter', 'unsort'];
const median = xs => {
  xs.sort((a, b) => a - b);
  return (xs[Math.floor(xs.length / 2)] + xs[Math.floor((xs.length - 1) / 2)]) / 2;
};
const expected = (key, defaults) => (process.env[key] || defaults).trim().split(/\s+/).map(Number);
const sizes = expected('TASKS', '12 100 1000'), levels = expected('VIEWERS', '2 6 24');
assert.deepEqual(trials.map(t => [t.tasks, t.viewers]), sizes.flatMap(n => levels.map(v => [n, v])));
console.log('Tasks | Viewers | Action | Changed rows | Median JSON B/viewer | Median last DOM ms');
for (const t of trials) {
  assert.equal(t.cycles, Number(process.env.CYCLES || 10));
  assert.equal(t.browser, trials[0].browser);
  assert.deepEqual(t.errors, []);
  assert.equal(t.writers, t.viewers - 1);
  assert.equal(t.pageSize ?? 0, page);
  assert.equal(t.recovered, t.writers + (page ? 1 : 2));
  assert.equal(t.rows.length, t.cycles * actions.length);
  for (const [i, row] of t.rows.entries()) {
    const sequence = !page ? actions : i < t.cycles * 3 ? actions.slice(0, 3) : actions.slice(3);
    const index = page && i >= t.cycles * 3 ? i - t.cycles * 3 : i;
    assert.equal(row.action, sequence[index % sequence.length]);
    assert.equal(row.fragments, ({insert: 1, edit: 1, filter: page / 2,
      unfilter: (page || t.tasks) / 2, next: page, previous: page})[row.action] || 0);
    assert.equal(row.bytes.length, t.viewers);
    assert.equal(row.dom.length, t.viewers);
    assert(row.dom.every(n => Number.isFinite(n) && n >= 0));
    assert(row.bytes.every(n => Number.isInteger(n) && n > 0));
  }
  for (const action of actions) {
    const rows = t.rows.filter(row => row.action === action);
    console.log([t.tasks, t.viewers, action, rows[0].fragments, median(rows.flatMap(r => r.bytes)),
      median(rows.map(r => Math.max(...r.dom))).toFixed(2)].join(' | '));
  }
}
console.log(`${trials.length} trials, ${trials.reduce((n,t) => n + t.rows.length, 0)} operations, ` +
  `${trials.reduce((n,t) => n + t.rows.length * t.viewers, 0)} viewer observations`);
