// Exercise the example's real Parenscript build, action responses and SSE clock.
const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

async function checkKeyed(page, compact) {
  const root = page.locator('#rows');
  const token = await page.locator('meta[name=fluxion-csrf]').getAttribute('content');
  const order = () => root.evaluate(el => [...el.children].map(row => row.dataset.fluxionKey));
  const post = async (action, revision) => {
    const result = await page.request.post(new URL('/test/' + action, page.url()).href,
      {headers: {'X-CSRF-Token': token}, data: {}});
    assert.equal(result.status(), 200);
    if (revision) await page.locator(`#rows[data-fluxion-keyed="${revision}"]`).waitFor();
  };
  // The counter page has no collection. Mount its target, then request
  // the server's real full snapshot without replacing the page.
  await page.evaluate(enable => {
    if (enable) document.head.insertAdjacentHTML('beforeend',
      '<meta name="fluxion-stream" content="compact-v1">');
    document.body.insertAdjacentHTML('beforeend', '<ul id="rows"></ul>');
    fluxionReconnect();
  }, compact);
  await page.locator('#rows[data-fluxion-keyed="0"]').waitFor();
  assert.deepEqual(await order(), ['1', '2', '3']);
  await page.evaluate(() => {
    const rows = document.querySelector('#rows');
    window.first = rows.children[0].querySelector('input');
    window.second = rows.children[1].querySelector('input');
    window.first.value = 'first draft';
    window.second.value = 'second draft';
    window.second.focus();
    window.second.setSelectionRange(1, 5, 'backward');
    window.relocations = 0;
    for (const name of ['moveBefore', 'insertBefore']) {
      const move = rows[name];
      if (move) rows[name] = function (node, anchor) {
        if (node.parentNode === this) window.relocations++;
        return move.call(this, node, anchor);
      };
    }
    window.moves = [];
    window.batches = [];
    FLUXIONEVENTSOURCE.addEventListener('fluxion-keyed', e => window.moves.push(JSON.parse(e.data)));
    FLUXIONEVENTSOURCE.addEventListener('fluxion-batch', e => {
      const [, ...ops] = JSON.parse(e.data);
      window.batches.push(...ops.filter(op => op[1] === '#rows'));
    });
  });
  const intact = async () => {
    assert.deepEqual(await page.evaluate(() => [
      first === document.querySelector('[data-fluxion-key="1"] input'),
      second === document.querySelector('[data-fluxion-key="2"] input'),
      second === document.activeElement, second.selectionStart, second.selectionEnd,
      second.selectionDirection, first.value, second.value,
    ]), [true, true, true, 1, 5, 'backward', 'first draft', 'second draft']);
  };
  await post('move', 1);
  assert.deepEqual(await order(), ['2', '3', '1']);
  assert.equal(await page.evaluate(() => window.relocations), 1);
  await intact();
  await post('insert', 2);
  assert.deepEqual(await order(), ['4', '2', '1']);
  if (compact) {
    const ops = await page.evaluate(() => batches);
    assert.deepEqual(ops[0], ['e', '#rows', 0, [], ['1', 2]]);
    assert.equal(ops[1][0], 'k');
    assert.equal(ops[1][3].length, 2);
    assert.deepEqual(ops[1][4], ['4', '2', '1']);
  } else {
    assert.deepEqual(await page.evaluate(() => moves.map(m => m.rows.length)), [0, 2]);
  }
  assert.equal(await root.locator('span').nth(1).innerText(), 'revised');
  await intact();
  await page.evaluate(() => {
    // Force the fallback when the focused node moves during recovery.
    document.querySelector('#rows').moveBefore = undefined;
    FLUXIONEVENTSOURCE.close();
  });
  await post('reorder');
  assert.deepEqual(await order(), ['4', '2', '1']);
  await page.evaluate(() => fluxionReconnect());
  await page.locator('#rows[data-fluxion-keyed="3"]').waitFor();
  assert.deepEqual(await order(), ['2', '4', '1']);
  assert.equal(await page.evaluate(() => window.relocations), 2);
  await intact();
  await post('delete', 4);
  assert.deepEqual(await order(), ['1', '4']);
  assert.equal(await page.evaluate(() => second.isConnected), false);
  assert.equal(await root.locator('input').first().inputValue(), 'first draft');
  await post('add-one', 5);
  assert.deepEqual(await order(), ['1', '5', '4']);
  await post('delete', 6);
  assert.deepEqual(await order(), ['1', '4']);
  await root.locator('[data-fluxion-key="4"] button').click();
  await page.locator('#rows[data-fluxion-keyed="7"]').waitFor({state: 'attached'});
  assert.deepEqual(await order(), []);
  if (compact) {
    await page.evaluate(() => { document.querySelector('#rows').dataset.fluxionKeyed = '0'; });
    const sync = page.waitForEvent('console', {
      predicate: msg => msg.text() === 'Fluxion SSE: synchronized gap',
    });
    await post('add-one');
    await sync;
    assert.deepEqual(await order(), ['1', '5', '4']);
    await post('delete', 9);
    assert.deepEqual(await order(), ['1', '4']);
  }
  console.log(`PASS ${compact ? 'compact' : 'legacy'} keyed moves, inserts, drafts, selection, recovery and deletes`);
}

async function checkRecovery(page, counter) {
  const context = page.context();
  const token = await page.locator('meta[name=fluxion-csrf]').getAttribute('content');
  // The API client shares the session cookie but not Chromium's offline switch.
  async function post(path) {
    const result = await context.request.post(new URL(path, page.url()).href, {
      headers: {'X-CSRF-Token': token}, data: {},
    });
    assert.equal(result.status(), 200);
    assert.equal(await result.text(), '');
  }
  const draft = page.getByLabel('Local draft');
  await draft.fill('Unsaved text');
  await draft.blur();
  const banner = page.locator('#fluxion-connection-banner');
  const sync = reason => page.waitForEvent('console', {
    predicate: msg => msg.text() === `Fluxion SSE: synchronized ${reason}`,
  });
  await context.setOffline(true);
  await post('/test/disconnect');
  await banner.filter({hasText: 'Reconnecting'}).waitFor();
  await post('/test/advance');
  await post('/test/advance');
  assert.match(await counter.innerText(), /Count: 1 /);
  const gap = sync('gap');
  await context.setOffline(false);
  await gap;
  assert.match(await counter.innerText(), /Count: 3 /);
  assert.equal(await draft.inputValue(), 'Unsaved text');

  const overflow = sync('overflow');
  await post('/test/overflow');
  await overflow;
  assert.match(await counter.innerText(), /Count: 4 /);
  assert.equal(await page.locator('.stale').count(), 0);
  assert.equal(await draft.inputValue(), 'Unsaved text');

  // The server commits the action; the browser never gets its response.
  let submitted = 0;
  await page.route('**/action/counter/increment', async route => {
    submitted++;
    const result = await route.fetch();
    assert.equal(result.status(), 200);
    await route.abort('failed');
  });
  await page.getByRole('button', {name: 'Increment'}).click();
  await page.getByText(/action may have succeeded/).waitFor();
  await counter.filter({hasText: 'Count: 5 '}).waitFor();
  assert.equal(submitted, 1);
  assert.equal(await draft.inputValue(), 'Unsaved text');
  assert.equal(await page.getByRole('button', {name: 'Increment'}).isEnabled(), true);

  await context.clearCookies();
  await page.evaluate(() => fluxionReconnect());
  await banner.filter({hasText: 'Session expired'}).waitFor();
  assert.equal(await draft.inputValue(), 'Unsaved text');
  console.log('PASS offline gap, overflow, draft, lost POST response and expired session');
}

async function check() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'});
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on('pageerror', error => { errors.push(error.message); console.error(error.message); });
    page.on('console', message => {
      if (message.text().includes('SSE')) console.log(message.text());
    });
    page.on('requestfailed', request => console.error(request.url(), request.failure()));
    page.setDefaultTimeout(8000);
    await page.goto('http://127.0.0.1:24001/');
    const counter = page.locator('#counter .count-display');
    assert.match(await counter.innerText(), /Count: 0 /);
    const clock = page.locator('#server-clock .clock-value');
    let previous = await clock.innerText();
    for (const [name, n] of [['Increment', 1], ['Increment', 2], ['Decrement', 1], ['Reset', 0]]) {
      const response = page.waitForResponse(r => r.url().endsWith('/action/counter/' + name.toLowerCase()));
      await page.getByRole('button', {name}).click();
      assert.equal((await response).status(), 200);
      await counter.filter({hasText: `Count: ${n} `}).waitFor();
    }
    // A writer that dies on its first flush can still deliver one patch.
    for (let i = 0; i < 3; i++) {
      await page.waitForFunction(old => {
        const text = document.querySelector('.clock-value').textContent;
        return text !== old && /\d\d:\d\d:\d\d/.test(text);
      }, previous);
      previous = await clock.innerText();
    }
    // Separate browser contexts must retain different values after a full render.
    const other = await browser.newPage();
    other.setDefaultTimeout(8000);
    other.on('pageerror', error => { errors.push(error.message); console.error(error.message); });
    other.on('console', message => {
      if (message.text().includes('SSE')) console.log('second:', message.text());
    });
    // Hold the real first snapshot until the independent POST has reached the DOM.
    await other.addInitScript(() => {
      if (sessionStorage.getItem('held-sync')) return;
      sessionStorage.setItem('held-sync', 'yes');
      const listen = EventSource.prototype.addEventListener;
      EventSource.prototype.addEventListener = function (kind, listener, options) {
        if (kind !== 'fluxion-sync') return listen.call(this, kind, listener, options);
        EventSource.prototype.addEventListener = listen;
        return listen.call(this, kind, event => {
          window.releaseSnapshot = () => listener.call(this, event);
        }, options);
      };
    });
    await other.goto(page.url());
    await other.waitForFunction(() => typeof window.releaseSnapshot === 'function');
    await Promise.all([
      page.getByRole('button', {name: 'Increment'}).click(),
      other.getByRole('button', {name: 'Decrement'}).click(),
    ]);
    const negative = other.locator('#counter .count-display');
    await counter.filter({hasText: 'Count: 1 '}).waitFor();
    await negative.filter({hasText: 'Count: -1 '}).waitFor();
    const refreshed = other.waitForEvent('console', {
      predicate: msg => msg.text().startsWith('Fluxion SSE: synchronized'),
    });
    await other.evaluate(() => window.releaseSnapshot());
    await refreshed;
    assert.match(await negative.innerText(), /Count: -1 /);
    console.log('PASS delayed initial snapshot did not undo the edit');
    await Promise.all([page.reload(), other.reload()]);
    assert.match(await counter.innerText(), /Count: 1 /);
    assert.match(await negative.innerText(), /Count: -1 /);
    await Promise.all([page, other].map(async tab => {
      const before = await tab.locator('.clock-value').innerText();
      await tab.waitForFunction(old => document.querySelector('.clock-value').innerText !== old, before);
    }));
    await checkKeyed(other, false);
    await checkKeyed(page, true);
    await checkRecovery(page, counter);
    assert.match(await negative.innerText(), /Count: -1 /);
    assert.deepEqual(errors, []);
    console.log(`PASS Chromium ${browser.version()}: independent sessions, reload, DOM patches and clock push`);
  } finally {
    await browser.close();
  }
}

check().catch(error => { console.error(error); process.exitCode = 1; });
