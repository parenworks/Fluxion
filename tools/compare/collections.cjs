const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

const tasks = Number(process.env.FX_TASKS), viewers = Number(process.env.FX_VIEWERS);
const cycles = Number(process.env.CYCLES || 10);
const pageSize = Number(process.env.PAGE_SIZE || 0);
if (pageSize) assert(Number.isInteger(pageSize) && pageSize >= 4 && pageSize % 2 === 0 && pageSize <= tasks / 2);
assert([12, 100, 1000].includes(tasks) && Number.isInteger(viewers) && viewers >= 2);
assert(Number.isInteger(cycles) && cycles > 0);
const errors = [], rows = [];
let revision = 0, edits = 0, serial = tasks, filtered = false, sorted = false;
let offset = 0, navigated = false;
const ids = Array.from({length: tasks}, (_, i) => i + 1);

function change(action) {
  switch (action) {
    case 'insert': ids.push(++serial); break;
    case 'move': ids.unshift(ids.pop()); break;
    case 'edit': edits++; break;
    case 'delete': assert.equal(ids.shift(), serial); break;
    case 'filter': filtered = !filtered; break;
    case 'sort': sorted = !sorted; break;
    case 'next': offset += pageSize; navigated = true; break;
    case 'previous': offset -= pageSize; break;
    default: throw Error(action);
  }
  revision++;
}

async function open(browser, index) {
  const page = await browser.newPage();
  page.setDefaultTimeout(10000);
  page.on('pageerror', e => errors.push(e.message));
  page.on('console', m => { if (m.type() === 'error') errors.push(m.text()); });
  const sync = page.waitForEvent('console', {
    predicate: m => m.text() === 'Fluxion SSE: synchronized initial'
  });
  await page.goto('http://127.0.0.1:24002/');
  await sync;
  await page.evaluate(i => {
    const root = document.querySelector('#list');
    const note = root.querySelector('input');
    note.value = `draft ${i}`;
    note.focus();
    note.setSelectionRange(1, 4, 'backward');
    const clock = () => performance.timeOrigin + performance.now();
    const token = document.querySelector('meta[name=fluxion-csrf]').content;
    window.post = async action => {
      const start = clock();
      const result = await fetch('/' + action, {method: 'POST', body: '{}',
        headers: {'Content-Type': 'application/json', 'X-CSRF-Token': token}});
      if (result.status !== 200 || (await result.text()) !== '') throw Error(`Failed ${action}`);
      return start;
    };
    window.inspectRows = () => ({
      order: Array.from(root.children, el => `${el.dataset.fluxionKey}=${el.querySelector('span').innerText}`),
      draft: [root.querySelector('input') === note, note === document.activeElement,
        note.value, note.selectionStart, note.selectionEnd, note.selectionDirection],
      revision: Number(root.dataset.fluxionKeyed),
    });
    window.arm = () => {
      window.received = new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(Error('Missing compact collection patch')), 10000);
        // The runtime's listener executes first. Its revision is checked separately.
        FLUXIONEVENTSOURCE.addEventListener('fluxion-batch', e => {
          const dom = clock();
          clearTimeout(timer);
          const [, op] = JSON.parse(e.data);
          resolve({dom, bytes: new TextEncoder().encode(e.data).length, kind: op[0],
            from: op[2], fragments: op[3].length, edit: op[0] === 'e' ? op[4] : null});
        }, {once: true});
      });
    };
  }, index);
  return page;
}

async function verify(pages) {
  const visible = ids.filter(id => !filtered || id % 2 === 0);
  if (sorted) visible.sort((a, b) => b - a);
  const page = pageSize ? visible.slice(offset, offset + pageSize) : visible;
  const order = page.map(id => `${id}=${id}:${id === 2 ? edits : 0}`);
  await Promise.all(pages.map(async (page, i) => {
    const actual = await page.evaluate(() => window.inspectRows());
    assert.equal(actual.revision, revision);
    assert.deepEqual(actual.order, order);
    if (!navigated) assert.deepEqual(actual.draft, [true, true, `draft ${i}`, 1, 4, 'backward']);
    else if (!offset) {
      assert.equal(actual.draft[0], false);
      assert.equal(await page.locator('#list input').inputValue(), '');
    } else assert.equal(await page.locator('#list input').count(), 0);
  }));
  assert.deepEqual(errors, []);
}

async function operation(pages, action) {
  const author = pages[revision % pages.length];
  await Promise.all(pages.map(page => page.evaluate(() => window.arm())));
  const start = await author.evaluate(a => window.post(a), action);
  const results = await Promise.all(pages.map(page => page.evaluate(() => window.received)));
  const {fragments, kind, edit} = results[0];
  for (const result of results) {
    assert.equal(result.from, revision);
    assert.equal(result.kind, kind);
    assert.deepEqual(result.edit, edit);
    assert.equal(result.fragments, fragments);
    assert(result.dom >= start);
  }
  if (['insert', 'move', 'delete'].includes(action)) {
    assert.equal(kind, 'e');
    assert.deepEqual(edit, action === 'insert' ? [String(serial + 1), tasks] :
      [String(serial), action === 'move' ? 0 : -1]);
  }
  change(action);
  const label = action === 'filter' && !filtered ? 'unfilter' :
    action === 'sort' && !sorted ? 'unsort' : action;
  const expected = {insert: 1, edit: 1, filter: pageSize / 2, unfilter: (pageSize || tasks) / 2,
    next: pageSize, previous: pageSize};
  assert.equal(fragments, expected[label] || 0);
  await verify(pages);
  return {action: label, bytes: results.map(r => r.bytes), fragments,
    dom: results.map(r => Number((r.dom - start).toFixed(3)))};
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'});
  try {
    const pages = await Promise.all(Array.from({length: viewers}, (_, i) => open(browser, i)));
    await verify(pages);
    const actions = pageSize ? ['filter', 'filter', 'edit'] :
      ['insert', 'move', 'edit', 'delete', 'filter', 'sort', 'filter', 'sort'];
    for (let cycle = 0; cycle <= cycles; cycle++) {
      for (const action of actions) {
        const row = await operation(pages, action);
        if (cycle) rows.push(row);
      }
    }
    // Keep a stale page alive while all other writers increment the same row.
    const stale = pages.at(-1), connected = pages.slice(0, -1);
    await stale.evaluate(() => FLUXIONEVENTSOURCE.close());
    const old = revision;
    await Promise.all(connected.map(p => p.evaluate(() => window.post('edit'))));
    connected.forEach(() => change('edit'));
    await Promise.all(connected.map(p => p.waitForFunction(rev =>
      Number(document.querySelector('#list').dataset.fluxionKeyed) === rev, revision)));
    await verify(connected);
    await operation(connected, 'filter');
    if (!pageSize) await operation(connected, 'sort');
    assert.equal(await stale.evaluate(() => window.inspectRows().revision), old);
    const sync = stale.waitForEvent('console', {
      predicate: m => m.text() === 'Fluxion SSE: synchronized gap'
    });
    await stale.evaluate(() => fluxionReconnect());
    await sync;
    await verify(pages);
    await operation(pages, 'edit');
    const recovered = revision - old - 1;
    if (pageSize) {
      await operation(pages, 'filter');
      // Navigation removes row 2. Its draft is not supposed to carry over
      // to the record occupying the same slot or to a newly mounted row.
      for (let i = 0; i < cycles; i++) {
        rows.push(await operation(pages, 'next'));
        rows.push(await operation(pages, 'previous'));
      }
    }
    console.log('COLLECTION ' + JSON.stringify({tasks, viewers, cycles, pageSize, browser: browser.version(),
      writers: connected.length, recovered, errors, rows}));
  } finally {
    await browser.close();
  }
}

run().catch(error => { console.error(error, errors); process.exitCode = 1; });
