// node --test work/tests/test-panel.cjs   (no WSL, proxy or network access needed)
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const project = path.join(__dirname, '../..');
const { createPanel, listen } = require('../../panel/server.cjs');

const ok = { code: 0, out: '', err: '' };
const input = () => ({
  nodes: [
    { name: 'A', type: 'hysteria2', server: '198.51.100.1', port: '443', password: 'node-secret', extra: { sni: 'example.com', 'obfs-password': 'obfs-secret' } },
    { name: 'B', type: 'socks5', server: '198.51.100.2', port: 1080 },
  ],
  exit: { server: '203.0.113.1', port: '1080', username: 'u', password: 'exit-secret' }, egressIp: '8.8.8.8',
});

async function fixture(t, overrides = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'panel-'));
  const dir = path.join(root, 'runtime/proxy');
  fs.mkdirSync(dir, { recursive: true });
  fs.copyFileSync(path.join(project, 'runtime/prepare-proxy.cjs'), path.join(root, 'runtime/prepare-proxy.cjs'));
  const calls = [];
  const log = name => async (...a) => { calls.push(name === 'ip' ? `ip ${a[0]}` : name); return ok; };
  const system = {
    distro: async () => 'running', hasProxyBinary: () => true, protect: log('protect'), closeGate: log('close'),
    setEgressIp: log('ip'), start: log('start'), stop: log('stop'),
    guardStatus: async () => ({ ...ok, out: JSON.stringify({ open: true, monitor_alive: true, expected_ip: '8.8.8.8', kernel_lease: 'elements = { 172.20.0.1 }' }) }),
    ...overrides,
  };
  const { server, token } = createPanel({ root, system });
  await listen(server, 0);
  t.after(() => { server.close(); fs.rmSync(root, { recursive: true, force: true }); });
  const port = server.address().port;
  const request = (name, data, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, path: name, method: data ? 'POST' : 'GET', headers: { 'X-Panel-Token': token, ...headers } }, res => {
      let s = ''; res.on('data', d => s += d).on('end', () => resolve({ status: res.statusCode, text: s, json: () => JSON.parse(s) }));
    });
    req.on('error', reject); req.end(data && JSON.stringify(data));
  });
  const json = f => JSON.parse(fs.readFileSync(path.join(dir, f)));
  return { dir, calls, request, json };
}

test('apply closes the gate before changing anything and reopens last', async t => {
  const f = await fixture(t);
  fs.writeFileSync(path.join(f.dir, 'node.json'), '{"name":"old","type":"socks5","server":"198.51.100.9","port":1}');
  const r = (await f.request('/api/apply', input())).json();
  assert.equal(r.ok, true, JSON.stringify(r));
  assert.deepEqual(f.calls, ['close', 'protect', 'ip 8.8.8.8', 'start']);
  assert.deepEqual(fs.readdirSync(f.dir).sort(), ['approved-exit.pin', 'exit.json', 'upstreams.json']);
  assert.equal(f.json('exit.json').udp, false);
  // The launcher's own generator accepts the result.
  const g = spawnSync(process.execPath, [path.join(f.dir, '../prepare-proxy.cjs'), '192.0.2.1', '192.0.2.2', 'NIC'], { encoding: 'utf8' });
  assert.equal(g.status, 0, g.stderr);
  assert.deepEqual(f.json('config.yaml').rules, ['MATCH,Pinned exit']);
});

test('secrets stay on the host and are kept only for the same endpoint', async t => {
  const f = await fixture(t);
  await f.request('/api/apply', input());
  const view = await f.request('/api/config');
  assert.doesNotMatch(view.text, /secret/);
  const c = view.json();
  const keep = { nodes: c.nodes, exit: c.exit, egressIp: '' };
  keep.nodes[0].name = 'Renamed';
  assert.equal((await f.request('/api/apply', keep)).json().ok, true);
  assert.equal(f.json('upstreams.json')[0].password, 'node-secret');
  assert.equal(f.json('upstreams.json')[0]['obfs-password'], 'obfs-secret');
  assert.equal(f.json('exit.json').password, 'exit-secret');
  keep.exit.server = '203.0.113.2';
  keep.nodes[0].origin = 'Renamed';
  const moved = await f.request('/api/apply', keep);
  assert.equal(moved.status, 400);
  assert.match(moved.text, /重新输入密码/);
  assert.equal(f.json('exit.json').server, '203.0.113.1');
});

test('invalid input never touches the gate or the files', async t => {
  const f = await fixture(t);
  const bad = [
    d => { d.nodes = []; }, d => { d.nodes[0].server = 'proxy.example.com'; }, d => { d.nodes[1].name = 'A'; },
    d => { d.nodes[0].extra['skip-cert-verify'] = true; }, d => { d.nodes[0].extra['dialer-proxy'] = 'B'; },
    d => { d.exit.port = 70000; }, d => { d.exit.password = ''; }, d => { d.egressIp = '192.168.1.1'; },
    d => { d.nodes[0].name = 'DIRECT'; }, d => { d.nodes[0].type = 'direct'; },
  ];
  for (const change of bad) {
    const d = input(); change(d);
    assert.equal((await f.request('/api/apply', d)).status, 400, String(change));
  }
  assert.deepEqual(f.calls, []);
  assert.deepEqual(fs.readdirSync(f.dir), []);
});

test('a failed step stops the sequence', async t => {
  const f = await fixture(t, { closeGate: async () => ({ code: 1, out: '', err: 'nope' }) });
  const r = (await f.request('/api/apply', input())).json();
  assert.equal(r.ok, false);
  assert.deepEqual(f.calls, []);
  assert.deepEqual(fs.readdirSync(f.dir), []);
});

test('concurrent changes are refused', async t => {
  let release;
  const f = await fixture(t, { start: () => new Promise(r => { release = () => r(ok); }) });
  const first = f.request('/api/start', {});
  while (!release) await new Promise(r => setTimeout(r, 5));
  assert.equal((await f.request('/api/close', {})).status, 409);
  release();
  assert.equal((await first).json().ok, true);
});

test('status trusts the kernel lease and does not boot a stopped distribution', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/api/status')).json().protected, true);
  const expired = await fixture(t, { guardStatus: async () => ({ ...ok, out: '{"open":true,"monitor_alive":true,"kernel_lease":"set {}"}' }) });
  assert.equal((await expired.request('/api/status')).json().protected, false);
  const stopped = await fixture(t, { distro: async () => 'stopped', guardStatus: () => assert.fail('booted') });
  assert.equal((await stopped.request('/api/status')).status, 200);
});

test('requests need the token and the exact host and origin', async t => {
  const f = await fixture(t);
  assert.equal((await f.request('/api/config', null, { 'X-Panel-Token': 'x' })).status, 401);
  assert.equal((await f.request('/api/config', null, { Host: 'evil.test' })).status, 403);
  assert.equal((await f.request('/api/close', {}, { Origin: 'http://evil.test' })).status, 403);
  assert.equal((await f.request('/../runtime/proxy/exit.json')).status, 404);
  assert.deepEqual(f.calls, []);
});

test('guest script replaces every embedded address', { skip: process.platform === 'win32' }, async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'guest-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const d of ['usr/local/sbin', 'usr/local/libexec', 'etc/claude-workspace', 'run/claude-egress-guard'])
    fs.mkdirSync(path.join(root, d), { recursive: true });
  const at = p => path.join(root, p);
  const real = f => fs.readFileSync(path.join(project, 'work/linux', f), 'utf8').replaceAll('@@EXPECTED_EGRESS_IPV4@@', '1.1.1.1');
  // Real assignment lines, but the guard must not touch this machine's firewall.
  const guard = `#!/bin/sh\necho "$@" >> '${at('calls')}'\nexit 0\n` + real('claude-egress-guard');
  fs.writeFileSync(at('usr/local/sbin/claude-egress-guard'), guard, { mode: 0o755 });
  fs.writeFileSync(at('usr/local/sbin/claude-verify-desktop'), real('verify-desktop-isolation.py'), { mode: 0o755 });
  fs.writeFileSync(at('usr/local/libexec/android-bridge-server.py'), real('android-bridge-server.py'), { mode: 0o755 });
  const monitor = spawn('python3', ['-c', 'import time; time.sleep(60)', 'claude-egress-guard', 'monitor'], { stdio: 'ignore' });
  t.after(() => monitor.kill());
  const gone = new Promise(r => monitor.on('exit', (_, signal) => r(signal)));
  await new Promise(r => setTimeout(r, 300));
  fs.writeFileSync(at('run/claude-egress-guard/monitor.pid'), String(monitor.pid));
  const script = fs.readFileSync(path.join(project, 'panel/set-egress-ip.py'), 'utf8');
  const run = ip => spawnSync('python3', ['-I', '-', ip], { input: script, encoding: 'utf8', env: { ...process.env, PANEL_TEST_ROOT: root } });
  assert.notEqual(run('10.0.0.1').status, 0);
  const r = run('8.8.4.4');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(await gone, 'SIGTERM');
  assert.equal(fs.readFileSync(at('usr/local/sbin/claude-egress-guard'), 'utf8'), guard.replaceAll('1.1.1.1', '8.8.4.4'));
  for (const p of ['usr/local/sbin/claude-verify-desktop', 'usr/local/libexec/android-bridge-server.py']) {
    assert.match(fs.readFileSync(at(p), 'utf8'), /^EXPECTED\s*=\s*'8\.8\.4\.4'/m);
    assert.equal(fs.statSync(at(p)).mode & 0o777, 0o755);
  }
  assert.equal(fs.readFileSync(at('etc/claude-workspace/expected-egress-ip'), 'utf8'), '8.8.4.4\n');
  assert.equal(run('8.8.4.4').stdout.trim(), 'unchanged');
  assert.equal(fs.readFileSync(at('calls'), 'utf8'), 'close egress_ip_change\n');
});
