// Drives the real panel backend on Windows: node panel-live.cjs EXIT_SERVER PUBLIC_IP
const assert = require('node:assert/strict');
const path = require('node:path');
const { createPanel, listen } = require('../../panel/server.cjs');
const [server, egressIp] = process.argv.slice(2);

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
