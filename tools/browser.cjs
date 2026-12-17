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
    const first = await clock.innerText();
    for (const [name, n] of [['Increment', 1], ['Increment', 2], ['Decrement', 1], ['Reset', 0]]) {
      const response = page.waitForResponse(r => r.url().endsWith('/action/counter/' + name.toLowerCase()));
      await page.getByRole('button', {name}).click();
      assert.equal((await response).status(), 200);
      await counter.filter({hasText: `Count: ${n} `}).waitFor();
    }
    await page.waitForFunction(old => {
      const text = document.querySelector('.clock-value').textContent;
      return text !== old && /\d\d:\d\d:\d\d/.test(text);
    }, first);
    assert.deepEqual(errors, []);
    console.log(`PASS Chromium ${browser.version()}: four actions, DOM patches and clock push`);
  } finally {
    await browser.close();
  }
}

check().catch(error => { console.error(error); process.exitCode = 1; });
