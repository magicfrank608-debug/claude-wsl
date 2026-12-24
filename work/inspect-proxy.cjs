const fs = require('node:fs');
const path = require('node:path');
const YAML = require('../runtime/tooling/node_modules/yaml');

const dir = path.join(process.env.APPDATA, 'io.github.clash-verge-rev.clash-verge-rev');
const config = YAML.parse(fs.readFileSync(path.join(dir, 'clash-verge.yaml'), 'utf8'));
const headers = config.secret ? { Authorization: `Bearer ${config.secret}` } : {};
async function main() {
  const response = await fetch(`http://${config['external-controller']}/proxies`, { headers });
  if (!response.ok) throw new Error(`Controller returned HTTP ${response.status}`);
  const { proxies } = await response.json();
  console.log(JSON.stringify({
    nodes: (config.proxies || []).map(p => ({ name: p.name, type: p.type,
      chained: Boolean(p['dialer-proxy']) })),
    groups: (config['proxy-groups'] || []).map(g => ({ name: g.name, type: g.type,
      selected: proxies[g.name]?.now })),
    tun: Boolean(config.tun?.enable),
    port: config['mixed-port'],
  }, null, 2));
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
