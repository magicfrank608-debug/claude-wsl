// The only place that touches Windows and WSL. Arguments are arrays; no shell strings.
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');

const DISTRO = 'Claude-WSL';
const GUARD = '/usr/local/sbin/claude-egress-guard';
const system32 = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32');
const WSL = path.join(system32, 'wsl.exe');
const POWERSHELL = path.join(system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe');

function run(file, args, { input = '', timeout = 15000 } = {}) {
  return new Promise(resolve => {
    const child = spawn(file, args, { windowsHide: true, env: { ...process.env, WSL_UTF8: '1' } });
    let out = '', err = '', settled = false;
    const finish = (code, message) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      child.stdout.destroy();
      child.stderr.destroy();
      const clean = s => s.replace(/\0/g, '').trim();
      resolve({ code, out: clean(out), err: clean(message || err) });
    };
    const timer = setTimeout(() => { child.kill(); finish(-1, '操作超时。'); }, timeout);
    child.stdout.setEncoding('utf8').on('data', d => { if (out.length < 200000) out += d; });
    child.stderr.setEncoding('utf8').on('data', d => { if (err.length < 200000) err += d; });
    child.on('error', e => finish(-1, e.message));
    // Not 'close': mihomo inherits these pipes from the launcher and keeps them open.
    child.on('exit', code => setTimeout(() => finish(code), 200));
    child.stdin.on('error', () => {});
    child.stdin.end(input);
  });
}

const guest = (args, options) => run(WSL, ['-d', DISTRO, '-u', 'root', '--exec', ...args], options);
const names = r => r.out.split(/\r?\n/).map(s => s.trim());
const launcher = (root, mode, timeout) => run(POWERSHELL, ['-NoProfile', '-ExecutionPolicy', 'Bypass',
  '-File', path.join(root, 'outputs', 'Start-Claude-WSL.ps1'), '-Mode', mode], { timeout });

module.exports = {
  // Listing does not boot the distribution; a guard query would.
  async distro() {
    if (names(await run(WSL, ['--list', '--running', '--quiet'])).includes(DISTRO)) return 'running';
    return names(await run(WSL, ['--list', '--quiet'])).includes(DISTRO) ? 'stopped' : 'missing';
  },
  guardStatus: () => guest([GUARD, 'status']),
  closeGate: () => guest([GUARD, 'close', 'manual_close']),
  setEgressIp: ip => guest(['/usr/bin/python3', '-I', '-', ip],
    { input: fs.readFileSync(path.join(__dirname, 'set-egress-ip.py'), 'utf8').replace(/\r/g, ''), timeout: 60000 }),
  start: root => launcher(root, 'Init', 180000),
  stop: root => launcher(root, 'Stop', 60000),
  hasProxyBinary: root => fs.existsSync(path.join(root, 'runtime', 'proxy', 'mihomo.exe')),
  // Same ACL as Initialize-ProxyInputs.ps1: SYSTEM, Administrators and the current user.
  async protect(dir) {
    const who = await run(path.join(system32, 'whoami.exe'), ['/user', '/fo', 'csv', '/nh']);
    const sid = /S-1-[\d-]+/.exec(who.out)?.[0];
    if (!sid) return { code: 1, err: '无法识别当前用户。' };
    return run(path.join(system32, 'icacls.exe'), [dir, '/inheritance:r', '/grant:r',
      '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', `*${sid}:(OI)(CI)F`]);
  },
  openBrowser: url => spawn(path.join(system32, 'rundll32.exe'), ['url.dll,FileProtocolHandler', url],
    { stdio: 'ignore', windowsHide: true }).on('error', () => {}),
};
