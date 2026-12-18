// Exercise the example's real Parenscript build, action responses and SSE clock.
const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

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
    await checkRecovery(page, counter);
    assert.match(await negative.innerText(), /Count: -1 /);
    assert.deepEqual(errors, []);
    console.log(`PASS Chromium ${browser.version()}: independent sessions, reload, DOM patches and clock push`);
  } finally {
    await browser.close();
  }
}

check().catch(error => { console.error(error); process.exitCode = 1; });
