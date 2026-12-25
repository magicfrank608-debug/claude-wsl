// node Download-Proxy.cjs ADDRESS PORT SOURCE TEST_URL [SYSTEM_PROXY]
// Writes runtime/proxy/download.yaml: a mihomo that carries the downloads of setup, first through the
// proxy of Windows, otherwise through the node entered in the panel. Prints which ones it can use.
// Setup deletes the file and stops the proxy before the egress guard opens the network.
const dns = require('node:dns');
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

async function build(runtime, [address, port, source, url, systemProxy]) {
  const proxies = [], groups = [], members = [], labels = [];
  let more = { dns: { enable: false } };
  if (systemProxy) {
    const { hostname, port: systemPort } = new URL(systemProxy);
    const { address: server } = await dns.promises.lookup(hostname, { family: 4 }).catch(() => ({}));
    if (server) {
      proxies.push({ name: 'Windows system proxy', type: 'http', server, port: Number(systemPort) || 80 });
      members.push('Windows system proxy');
      labels.push('系统代理');
    }
  }
  // The same generator as for the dedicated proxy, so both accept the same settings.
  const made = spawnSync(process.execPath, [path.join(runtime, 'prepare-proxy.cjs'), address, source, 'download', '--print'], { encoding: 'utf8', maxBuffer: 64 << 20 });
  if (made.status === 0) {
    const saved = JSON.parse(made.stdout);
    const exit = saved.proxies.find(p => p.name === 'Pinned exit');
    // The node in front of the fixed exit is enough and saves the traffic of the fixed exit.
    const node = exit?.['dialer-proxy'] ?? 'Pinned exit';
    proxies.push(...saved.proxies.filter(p => p !== exit || node === 'Pinned exit'));
    groups.push(...(saved['proxy-groups'] ?? []));
    members.push(node);
    labels.push('界面里填的节点');
    more = saved['proxy-providers'] ? {
      'proxy-providers': saved['proxy-providers'],
      dns: { enable: true, ipv6: false, nameserver: ['system'], 'proxy-server-nameserver': saved.dns['proxy-server-nameserver'] },
    } : more;
  }
  if (!members.length) return null;
  return { labels, config: {
    port: Number(port), 'allow-lan': address !== '127.0.0.1', 'bind-address': address,
    'lan-allowed-ips': [`${source}/32`],
    mode: 'rule', ipv6: false, 'log-level': 'silent', 'find-process-mode': 'off', 'geo-auto-update': false,
    'external-controller': '', tun: { enable: false }, ...more, proxies,
    'proxy-groups': [...groups, { name: 'Setup downloads', type: 'fallback', proxies: members, url, interval: 60, timeout: 5000, 'max-failed-times': 2, lazy: false }],
    rules: ['MATCH,Setup downloads'],
  } };
}

async function main() {
  const runtime = path.join(__dirname, '..', 'runtime');
  const made = await build(runtime, process.argv.slice(2));
  if (!made) { process.exitCode = 1; return; }
  fs.writeFileSync(path.join(runtime, 'proxy', 'download.yaml'), JSON.stringify(made.config), { mode: 0o600 });
  console.log(made.labels.join('、'));
}
main().catch(() => { process.exitCode = 1; });
