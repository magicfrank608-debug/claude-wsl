// Local control panel for the dedicated proxy and the fixed-egress guard.
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { randomBytes, timingSafeEqual } = require('node:crypto');
const config = require('./config.cjs');

const tail = r => (r.err || r.out || `退出码 ${r.code}`).slice(-800);

function createPanel({ root, system, token = randomBytes(24).toString('hex') }) {
  let job = null;

  async function status() {
    const distro = await system.distro();
    const result = { distro, proxyBinary: system.hasProxyBinary(root), protected: false, guard: null, job };
    if (distro !== 'running') return result;
    const r = await system.guardStatus();
    try {
      const s = JSON.parse(r.out);
      result.guard = {
        open: Boolean(s.open), monitorAlive: Boolean(s.monitor_alive), expectedIp: s.expected_ip ?? null,
        reason: s.reason ?? null, checkedAt: s.checked_at ?? null, probes: s.probes ?? [],
        lastFailure: s.last_failure ?? null, lastRecovery: s.last_auto_recovery_at ?? null,
        recovery: [s.recovery_successes ?? 0, s.auto_recovery_checks ?? 3],
      };
      // The kernel lease is the ground truth; status.json alone can be stale.
      result.protected = Boolean(s.open && s.monitor_alive && /elements\s*=/.test(s.kernel_lease || ''));
    } catch { result.guardError = tail(r); }
    return result;
  }

  // One change at a time. Each step is visible to the page while it runs.
  async function runJob(title, work) {
    if (job?.running) throw Object.assign(new Error('另一项操作正在进行。'), { status: 409 });
    const current = job = { title, running: true, ok: null, steps: [] };
    const step = async (name, action) => {
      const entry = { name, state: 'running', detail: '' };
      current.steps.push(entry);
      try {
        const r = await action();
        if (r && r.code !== undefined && r.code !== 0) throw new Error(tail(r));
        entry.state = 'done';
        return r;
      } catch (e) { entry.state = 'failed'; entry.detail = e.message; throw e; }
    };
    const note = (name, detail) => current.steps.push({ name, state: 'skipped', detail });
    try { await work(step, note); current.ok = true; }
    catch (e) {
      current.ok = false;
      if (!current.steps.some(s => s.state === 'failed'))
        current.steps.push({ name: title, state: 'failed', detail: e.message });
    } finally { current.running = false; }
    return current;
  }

  const requireBinary = () => {
    if (!system.hasProxyBinary(root))
      throw new config.InputError('缺少 runtime/proxy/mihomo.exe，请先运行 Claude-WSL.cmd setup。');
  };
  const start = step => step('启动代理并核验出口 IP', async () => {
    const r = await system.start(root);
    if (r.code === 0) return r;
    // The launcher only reports that verification failed; the guard knows what the sites saw.
    const probes = await status().then(s => s.guard?.probes ?? [], () => []);
    const seen = [...new Set(probes.map(p => p.ip).filter(Boolean))];
    if (r.err) throw new Error(tail(r));
    if (seen.length) throw new Error(`网站看到的 IP 是 ${seen.join('、')}，与预期不符。`);
    throw new Error('两个检测站点都没有响应。请检查代理的地址、端口和密码。如果都正确，重新运行 Claude-WSL.cmd setup 检查防火墙规则。');
  });

  const actions = {
    validate: async input => { requireBinary(); config.stage(root, input, false); return { ok: true }; },
    apply: async input => {
      requireBinary();
      config.stage(root, input, false);
      return runJob('保存并应用', async (step, note) => {
        const distro = await system.distro();
        if (distro === 'running') await step('先断开当前网络', () => system.closeGate());
        let saved;
        await step('写入代理配置', async () => {
          const acl = await system.protect(config.paths(root).dir);
          if (acl.code !== 0) throw new Error('无法收紧私有目录权限：' + tail(acl));
          saved = config.stage(root, input, true);
        });
        if (distro === 'missing')
          return note('启动代理并核验出口 IP', '未安装 Claude-WSL 发行版。代理配置已保存，公网出口 IP 需在部署发行版后再设置。');
        if (saved.egressIp) {
          await step('锁定公网出口 IP', async () => {
            const r = await system.setEgressIp(saved.egressIp);
            if (r.code !== 0 && /Expected boot/.test(r.err))
              throw new Error('Linux 端版本过旧，请先运行 Claude-WSL.cmd setup 更新。');
            return r;
          });
        }
        await start(step);
      });
    },
    start: () => { requireBinary(); return runJob('恢复网络', start); },
    close: () => runJob('立即断网', async (step, note) => {
      if (await system.distro() !== 'running') return note('关闭出口', '发行版未运行，本来就没有网络。');
      await step('关闭出口', () => system.closeGate());
    }),
    stop: () => runJob('停止 WSL', step => step('停止发行版和专用代理', () => system.stop(root))),
  };

  const authorized = req => {
    const given = Buffer.from(String(req.headers['x-panel-token'] || ''));
    const wanted = Buffer.from(token);
    return given.length === wanted.length && timingSafeEqual(given, wanted);
  };

  async function body(req) {
    const chunks = [];
    let size = 0;
    for await (const chunk of req) {
      if ((size += chunk.length) > 262144) throw new config.InputError('请求过大。');
      chunks.push(chunk);
    }
    try { return JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}'); }
    catch { throw new config.InputError('请求不是有效的 JSON。'); }
  }

  const server = http.createServer(async (req, res) => {
    const send = (code, data) => {
      res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
      res.end(JSON.stringify(data));
    };
    try {
      const host = `127.0.0.1:${server.address().port}`;
      // Exact Host and Origin checks defeat DNS rebinding and cross-site requests.
      if (req.headers.host !== host || (req.headers.origin && req.headers.origin !== `http://${host}`))
        return send(403, { error: '拒绝访问。' });
      if (req.method === 'GET' && req.url === '/') {
        const nonce = randomBytes(16).toString('base64');
        res.writeHead(200, {
          'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store',
          'Referrer-Policy': 'no-referrer', 'X-Content-Type-Options': 'nosniff',
          'Content-Security-Policy': `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'nonce-${nonce}'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
        });
        return res.end(fs.readFileSync(path.join(__dirname, 'index.html'), 'utf8').replaceAll('__NONCE__', nonce));
      }
      if (!req.url.startsWith('/api/')) return send(404, { error: '不存在。' });
      if (!authorized(req)) return send(401, { error: '会话已失效，请用终端里显示的完整地址重新打开。' });
      const name = req.url.slice(5);
      if (req.method === 'GET' && name === 'status') return send(200, await status());
      if (req.method === 'GET' && name === 'config') return send(200, config.publicView(config.paths(root).dir));
      if (req.method === 'POST' && Object.hasOwn(actions, name)) return send(200, await actions[name](await body(req)));
      send(404, { error: '不存在。' });
    } catch (e) {
      const known = e instanceof config.InputError ? 400 : e.status;
      if (!known) console.error(e.message);
      if (!res.headersSent) send(known || 500, { error: known ? e.message : '内部错误，详见终端。' });
    }
  });
  return { server, token };
}

function listen(server, port) {
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, '127.0.0.1', () => { server.off('error', reject); resolve(); });
  });
}

async function main() {
  if (process.platform !== 'win32') throw new Error('请在 Windows 上运行：Claude-WSL.cmd panel');
  const system = require('./system.cjs');
  const { server, token } = createPanel({ root: path.join(__dirname, '..'), system });
  await listen(server, 17890).catch(() => listen(server, 0));
  const url = `http://127.0.0.1:${server.address().port}/#${token}`;
  console.log(`控制面板已启动，仅本机可访问：\n  ${url}\n\n地址含访问令牌，请勿分享。关闭此窗口即退出面板，不影响正在运行的代理和守卫。`);
  system.openBrowser(url);
}

module.exports = { createPanel, listen };
if (require.main === module) main().catch(e => { console.error(e.message); process.exitCode = 1; });
