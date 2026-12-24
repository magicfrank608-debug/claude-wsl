const fs = require('node:fs');
const vm = require('node:vm');
const puppeteer = require('/home/claude/.cache/claude-audit-tools/node_modules/puppeteer-core');

async function main() {
  if (process.getuid() === 0 || fs.readlinkSync('/proc/self/ns/net') !==
      fs.readFileSync('/run/claude-workspace/netns-id', 'utf8').trim())
    throw new Error('Use the isolated non-root launcher.');
  const prefs = Object.create(null);
  vm.runInNewContext(fs.readFileSync(process.env.HOME + '/.mozilla/claude-workspace/user.js', 'utf8'),
    { user_pref: (name, value) => { prefs[name] = value; } }, { timeout: 1000 });
  const browser = await puppeteer.launch({ browser: 'firefox', protocol: 'webDriverBiDi',
    executablePath: '/opt/firefox/firefox', headless: true, extraPrefsFirefox: prefs,
    defaultViewport: { width: 1000, height: 600 }, timeout: 30000 });
  try {
    const page = await browser.newPage();
    await page.goto('https://api.ipify.org?format=json', { waitUntil: 'domcontentloaded', timeout: 30000 });
    const result = await page.evaluate(() => ({
      ip: JSON.parse(document.body.innerText).ip,
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
      offsetMinutes: new Date().getTimezoneOffset(),
    }));
    if (result.ip !== '168.158.149.80' || result.timezone !== 'America/Phoenix' || result.offsetMinutes !== 420)
      throw new Error('Unexpected Firefox environment: ' + JSON.stringify(result));
    console.log(JSON.stringify({ ...result, browser: await browser.version(),
      protocol: 'WebDriver BiDi', checkedAt: new Date().toISOString(), result: 'Verified' }));
  } finally {
    await browser.close();
  }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
