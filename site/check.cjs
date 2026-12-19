const assert = require('node:assert/strict');
const {readFileSync} = require('node:fs');
const {join} = require('node:path');
const {chromium} = require('playwright-core');

const url = process.argv[2] || 'http://127.0.0.1:5310/';
const source = readFileSync(join(__dirname, 'counter.lisp'), 'utf8');

async function check() {
  const browser = await chromium.launch({executablePath: process.env.CHROMIUM || '/usr/bin/chromium'});
  const errors = [];
  async function load(page) {
    const ready = page.waitForEvent('console', {predicate: m => m.text().includes('synchronized initial')});
    await page.goto(url);
    await ready;
    await page.evaluate(() => document.fonts.ready);
  }
  async function open() {
    const page = await browser.newPage({reducedMotion: 'reduce'});
    page.setDefaultTimeout(8000);
    page.on('pageerror', e => errors.push(e.message));
    page.on('console', m => { if (m.type() === 'error') errors.push(m.text()); });
    page.on('response', r => { if (!r.ok()) errors.push(`${r.status()} ${r.url()}`); });
    await load(page);
    return page;
  }
  try {
    const [a, b] = await Promise.all([open(), open()]);
    assert.equal((await a.locator('.source code').textContent()).trim(), source.slice(source.indexOf('(defcomponent')).trim());
    assert(await a.evaluate(() => [...document.images].every(image => image.naturalWidth)
      && [...document.querySelectorAll('a[href^="#"]')].every(link => document.querySelector(link.hash))));
    for (const width of [1440, 1024, 768, 390, 320]) {
      await a.setViewportSize({width, height: 870});
      assert(await a.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `overflow at ${width}`);
    }
    await a.getByRole('link', {name: 'Live example'}).click();
    await a.getByRole('button', {name: 'Add one'}).click();
    await a.locator('output').getByText('1', {exact: true}).waitFor();
    assert.equal(await b.locator('output').innerText(), '0');
    await load(a);
    assert.equal(await a.locator('output').innerText(), '1');
    assert.deepEqual(errors, []);
    console.log('PASS component source, layout, assets, navigation, live action, isolation and reload');
  } finally {
    await browser.close();
  }
}
check().catch(error => { console.error(error); process.exitCode = 1; });
