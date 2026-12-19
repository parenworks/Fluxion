// Two documents, one cookie. Run against the standalone project site.
const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

async function check() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'});
  const url = process.argv[2] || 'http://127.0.0.1:5310/';
  const failures = [];
  const context = await browser.newContext();
  context.setDefaultTimeout(10000);
  const sync = page => page.waitForEvent('console', {
    predicate: message => message.text().startsWith('Fluxion SSE: synchronized')
  });
  const open = async () => {
    const page = await context.newPage();
    page.on('pageerror', err => failures.push(err.message));
    page.on('console', msg => {
      if (/reconnecting|gave up|update failed/.test(msg.text())) failures.push(msg.text());
    });
    await Promise.all([sync(page), page.goto(url)]);
    return page;
  };
  const click = page => page.locator('#counter button').evaluate(button => button.click());
  const expect = (page, n) => page.locator('output').getByText(String(n), {exact: true}).waitFor();
  try {
    const a = await open();
    const b = await open();
    const view = page => page.evaluate(() => new URL(FLUXIONEVENTSOURCE.url).searchParams.get('view'));
    const id = await view(a);
    assert(id && id !== await view(b));
    await click(a);
    await expect(b, 1);
    await Promise.all([sync(a), a.evaluate(() => fluxionReconnect())]);
    assert.equal(await view(a), id);
    // Deliver an old POST after the sibling's newer snapshot.
    let release;
    const held = new Promise(resolve => { release = resolve; });
    await a.route('**/action/counter/add', async route => {
      const response = await route.fetch();
      await held;
      await route.fulfill({response});
    }, {times: 1});
    await click(a);
    await expect(b, 2);
    await click(b);
    await expect(a, 3);
    const delivered = a.waitForResponse(r => r.request().method() === 'POST');
    release();
    await delivered;
    await a.waitForTimeout(250);
    assert.equal(await a.locator('output').innerText(), '3');
    for (let n = 5; n <= 9; n += 2) {
      await Promise.all([click(a), click(b)]);
      await Promise.all([expect(a, n), expect(b, n)]);
    }
    await b.close();
    await a.waitForTimeout(5500);
    await click(a);
    await expect(a, 10);
    assert.deepEqual(failures, []);
    console.log('PASS shared cookie, reconnect, reordered POST, simultaneous edits and close');
  } finally {
    await browser.close();
  }
}

check().catch(error => { console.error(error); process.exitCode = 1; });
