// node Forward-Port.cjs PORT: open a development server of the workspace in Windows.
// Listens on this computer only. The workspace gains no way out through it.
const net = require('node:net');
const path = require('node:path');
const { spawn } = require('node:child_process');

function forward(port, connect) {
  const server = net.createServer(socket => {
    const child = connect(port);
    socket.on('error', () => {}).on('close', () => child.kill());
    child.on('error', () => socket.destroy());
    child.stdin.on('error', () => {});
    socket.pipe(child.stdin);
    child.stdout.pipe(socket);
  });
  return new Promise((resolve, reject) => server.once('error', reject).listen(port, '127.0.0.1', () => resolve(server)));
}

function main() {
  const port = Number(process.argv[2]);
  if (!Number.isInteger(port) || port < 1024 || port > 65535 || port === 3128)
    throw new Error('用法：.\\Claude-WSL forward 5173（端口须为 1024–65535，3128 除外）');
  const wsl = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'wsl.exe');
  const connect = p => spawn(wsl, ['-d', 'Claude-WSL', '-u', 'root', '--exec', '/usr/local/sbin/claude-port-bridge', String(p)], { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
  return forward(port, connect).then(() =>
    console.log(`已转发。请在 Windows 浏览器打开 http://localhost:${port}\n只有这台电脑能访问。关闭这个窗口就会停止转发。`));
}

module.exports = { forward };
if (require.main === module) {
  Promise.resolve().then(main).catch(e => {
    console.error(e.code === 'EADDRINUSE' ? `Windows 上的 ${process.argv[2]} 端口已被占用。请让开发服务换一个端口。` : e.message);
    process.exitCode = 1;
  });
}
