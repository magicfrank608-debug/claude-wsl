#!/usr/bin/python3
from pathlib import Path
import shutil
p=Path('/home/claude/.codex/AGENTS.md')
text=p.read_text()
start=text.index('## 本机已知问题：')
end=text.index('## 怎么调用',start)
new='''## 本机沙箱与 WSLg 挂载（2026-10-16 已修复）
本机曾出现 `bwrap: Can't mkdir parents for /mnt/wslg/distro/tmp/codex-daemon-1000: Permission denied`。
原因是隔离启动器把 WSLg 的发行版别名遮成权限 000，与 Codex 遮蔽自身通信目录的挂载冲突；并非 Claude 执行报错。
启动器现在使用只读空 tmpfs，并预留空的 `tmp/codex-daemon-1000` 挂载位置；真实发行版别名、Windows 共享仍不可访问。
现有桌面会话也已应用修复。已在保留 Codex 沙箱的情况下成功运行 `codex sandbox -- claude --version`。
可以按正常沙箱权限调用 Claude。若再次出现 bwrap 挂载错误，应报告实际报错并停止，不自行放宽或绕过沙箱。
调用模型仍须遵守现有网络和文件权限；版本命令成功不代表所有模型请求、写入和认证都已验证。

'''
backup=p.with_name(p.name+'.before-codex-mount-fix')
if not backup.exists(): shutil.copy2(p,backup)
p.write_text(text[:start]+new+text[end:])
p=Path('/home/claude/.claude/CLAUDE.md')
text=p.read_text()
start=text.index('## 本机已知问题：')
end=text.index('## 怎么调用',start)
new='''## 本机 Codex 沙箱与 WSLg 挂载（2026-10-16 已修复）
本机曾出现 `bwrap: Can't mkdir parents for /mnt/wslg/distro/tmp/codex-daemon-1000: Permission denied`。
隔离启动器已将冲突的 000 目录遮罩改为只读空 tmpfs，并预留 Codex 所需空挂载位置；真实别名目录和 Windows 共享仍受隔离。
现有桌面会话也已应用修复，并已成功运行沙箱内的 Claude 版本命令。
可以正常让 Codex 按 `read-only` 或经授权的 `workspace-write` 权限读取工作材料、审查差异；不再强制只通过 stdin 提供材料。
若再次出现挂载错误，应报告实际报错并停止，不放宽或绕过沙箱。模型调用、认证和写权限仍须遵守正常限制。

'''
backup=p.with_name(p.name+'.before-codex-mount-fix')
if not backup.exists(): shutil.copy2(p,backup)
p.write_text(text[:start]+new+text[end:])
print('Updated local collaboration notes; preserved stop-on-sandbox-error rule.')