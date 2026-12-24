const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');
const privateDir = path.join(__dirname, 'proxy');

// Never forward parser excerpts from files containing passwords to launcher logs.
function readPrivate(file) {
  try {
    return JSON.parse(fs.readFileSync(path.join(privateDir, file), 'utf8'));
  } catch {
    throw new Error('Cannot read or parse private input: ' + file);
  }
}

function publish(file, data) {
  const dest = path.join(privateDir, file);
  const tmp = dest + '.' + require('node:crypto').randomUUID() + '.tmp';
  try {
    fs.writeFileSync(tmp, data, { flag: 'wx', mode: 0o600 });
    fs.renameSync(tmp, dest);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
}

async function main() {
  const [gateway, sourceIp, physicalInterface] = process.argv.slice(2);
  if (!net.isIPv4(gateway) || !net.isIPv4(sourceIp) || !physicalInterface)
    throw new Error('Expected gateway IPv4, WSL source IPv4 and physical interface.');
  const proxies = readPrivate('racknerd-auto.json');
  const names = ['Hysteria 2', 'Cloudflare', 'Vision'].map(s => 'RackNerd San Jose ' + s);
  if (!Array.isArray(proxies) || proxies.length !== 3 || proxies.some((p,i) => !p || p.name !== names[i] ||
      p.type !== ['hysteria2','vless','vless'][i] || !net.isIPv4(p.server) ||
      !Number.isInteger(p.port) || p.port < 1 || p.port > 65535 ||
      p['skip-cert-verify'] || p['dialer-proxy']))
    throw new Error('Invalid RackNerd upstreams; offline.');
  const node = { name: 'RackNerd Auto', type: 'fallback', proxies: names,
    url: 'https://www.google.com/generate_204', 'expected-status': '204',
    interval: 180, timeout: 8500, lazy: true };
  const targetName = 'IPRoyal-ISP';
  if (fs.existsSync(path.join(privateDir, 'mars.json')))
    throw new Error('Ambiguous ISP configuration; offline.');
  const exit = readPrivate('iproyal.json');
  if (!exit || exit.name !== targetName || exit.type !== 'socks5' || exit.server !== '168.158.149.80' ||
      !Number.isInteger(exit.port) || exit.port < 1 || exit.port > 65535 ||
      typeof exit.username !== 'string' || !exit.username ||
      typeof exit.password !== 'string' || !exit.password ||
      exit['dialer-proxy'] !== 'Pinned-VPS' || exit.udp !== false)
    throw new Error('Invalid ISP SOCKS5 configuration; refusing to fall back to the VPS exit.');
  proxies.push({...exit, 'dialer-proxy': node.name});
  const config = {
    port: 17897,
    'allow-lan': true,
    'bind-address': gateway,
    'lan-allowed-ips': [`${sourceIp}/32`],
    'lan-disallowed-ips': [],
    mode: 'rule',
    ipv6: false,
    'log-level': 'warning',
    'find-process-mode': 'off',
    'interface-name': physicalInterface,
    'geo-auto-update': false,
    'external-controller': '',
    tun: { enable: false },
    dns: {
      enable: true,
      ipv6: false,
      'enhanced-mode': 'redir-host',
      'respect-rules': true,
      'default-nameserver': [`https://1.1.1.1/dns-query#${targetName}`],
      nameserver: [`https://1.1.1.1/dns-query#${targetName}`],
      'proxy-server-nameserver': [`https://1.1.1.1/dns-query#${targetName}`],
    },
    proxies,
    'proxy-groups': [node],
    rules: [`MATCH,${targetName}`],
  };
  publish('config.yaml', JSON.stringify(config, null, 2));
  publish('binding.json', JSON.stringify({gateway, sourceIp, physicalInterface}));
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
