// Drives the real panel backend on Windows: node panel-live.cjs EXIT_SERVER PUBLIC_IP [install]
const assert = require('node:assert/strict');
const path = require('node:path');
const { createPanel, listen } = require('../../panel/server.cjs');
const fs = require('node:fs');
const os = require('node:os');
const [server, egressIp, mode] = process.argv.slice(2);
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));

async function main() {
  const panel = createPanel({ root: path.join(__dirname, '../..'), system: require('../../panel/system.cjs') });
  await listen(panel.server, 0);
  const call = async (name, data) => {
    const r = await fetch(`http://127.0.0.1:${panel.server.address().port}/api/${name}`, {
      method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': panel.token }, body: data && JSON.stringify(data) });
    return { status: r.status, body: await r.json() };
  };
  const step = async (label, name, data, ok = true) => {
    const { body } = await call(name, data);
    if (body.ok !== ok) throw new Error(`${label}: ${JSON.stringify(body, null, 1)}`);
    console.log('ok   ' + label);
  };
  const config = { nodes: [], exit: { type: 'socks5', server, port: 11080, username: 'tester', password: 'test-password' }, egressIp };
  if (mode === 'install') {
    const before = (await call('environment')).body;
    assert.deepEqual([before.distro, before.checks.filter(c => !c.ok && !c.later)], ['missing', []], JSON.stringify(before));
    const accepted = await call('install', { mode: 'install', components: ['core'], proxy: config });
    assert.equal(accepted.status, 200, JSON.stringify(accepted.body));
    let job, percent = false;
    do { await wait(500); ({ job } = (await call('status')).body); percent ||= job.percent > 0; } while (job.running);
    console.log(job.steps.map(s => `     ${s.state} ${s.name} ${s.detail}`).join('\n'));
    if (!job.ok) throw new Error(job.log.slice(-40).join('\n'));
    assert.ok(percent, 'download progress');
    assert.equal((await call('status')).body.protected, true);
    assert.deepEqual((await call('environment')).body.installed, ['core']);
    console.log('ok   one click installs everything and verifies the fixed IP');
    await step('desktop shortcut', 'shortcut', {});
    assert.ok(fs.existsSync(path.join(os.homedir(), 'Desktop', 'Claude-WSL.lnk')));
    const marker = path.join(os.tmpdir(), 'claude wsl opened.txt');
    require('../../panel/system.cjs').open(path.join(__dirname, '../..'), `help > "${marker}"`);
    for (let i = 0; i < 40 && !(fs.existsSync(marker) && fs.readFileSync(marker, 'utf8').includes('Maintain')); i++) await wait(250);
    assert.match(fs.readFileSync(marker, 'utf8'), /Maintain/);
    console.log('ok   launch buttons open a console');
  }
  await step('apply opens the verified exit', 'apply', config);
  assert.equal((await call('status')).body.protected, true);
  assert.doesNotMatch(JSON.stringify((await call('config')).body), /test-password/);
  await step('manual close', 'close', {});
  assert.equal((await call('status')).body.protected, false);
  await step('a wrong expected address is refused', 'apply', { ...config, egressIp: '8.8.8.8' }, false);
  assert.equal((await call('status')).body.protected, false);
  await step('the right address is accepted again', 'apply', { ...config, exit: { ...config.exit, password: '' } });
  assert.equal((await call('status')).body.protected, true);
  panel.server.close();
}
main().then(() => process.exit(0), e => { console.error(e.message); process.exit(1); });
