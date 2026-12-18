// Exercise the example's real Parenscript build, action responses and SSE clock.
const assert = require('node:assert/strict');
const {chromium} = require('playwright-core');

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
    other.on('pageerror', error => errors.push(error.message));
    await other.goto(page.url());
    await Promise.all([
      page.getByRole('button', {name: 'Increment'}).click(),
      other.getByRole('button', {name: 'Decrement'}).click(),
    ]);
    const negative = other.locator('#counter .count-display');
    await counter.filter({hasText: 'Count: 1 '}).waitFor();
    await negative.filter({hasText: 'Count: -1 '}).waitFor();
    await Promise.all([page.reload(), other.reload()]);
    assert.match(await counter.innerText(), /Count: 1 /);
    assert.match(await negative.innerText(), /Count: -1 /);
    await Promise.all([page, other].map(async tab => {
      const before = await tab.locator('.clock-value').innerText();
      await tab.waitForFunction(old => document.querySelector('.clock-value').innerText !== old, before);
    }));
    assert.deepEqual(errors, []);
    console.log(`PASS Chromium ${browser.version()}: six actions, independent sessions, reload, DOM patches and clock push`);
  } finally {
    await browser.close();
  }
}

check().catch(error => { console.error(error); process.exitCode = 1; });
