# CodexManager 客户端部署包

这个文件夹包含客户端连接远端 CodexManager 所需的全部非秘密文件：

- hosts 映射：`codexmanager.tools.home.arpa -> 192.168.20.36`
- 当前远端 Caddy 公共根证书：`CaddyLocalRootCA.crt`
- macOS / Windows 环境安装器
- macOS / Windows 平台 Key 工具
- macOS 备份恢复工具

包内不包含平台 Key、ChatGPT Token、Caddy 私钥、SSH 私钥或其他秘密。

## 推荐安装顺序

### macOS

1. 保持整个文件夹内容完整，双击 `InstallCodexManagerClient.command`。
2. 按提示输入 Mac 管理员密码；安装器会更新 hosts、安装根证书并检查 HTTPS。
3. 双击 `CodexKeyTool.command`，输入分配给这台电脑的平台 Key。
4. 完全退出并重新打开 Codex App。
5. 如需回退，双击 `RestoreCodexBackup.command`。

### Windows

1. 保持整个文件夹内容完整，双击 `InstallCodexManagerClient.cmd`。
2. 接受 UAC 管理员授权；安装器会更新 hosts、安装根证书并检查 HTTPS。
3. 完全退出 Codex App，双击 `CodexKeyTool.cmd`，点击 `Apply config`。
4. 启动 Codex App，选择 `Sign in another way -> API Key`，输入分配给这台电脑的平台 Key。

环境安装器每次修改 hosts 前都会在原目录创建带时间戳的备份。

## 文件说明

| 文件 | 平台 | 用途 |
| --- | --- | --- |
| `hosts.txt` | 两者 | 需要写入系统 hosts 的精确映射，便于人工核对 |
| `CaddyLocalRootCA.crt` | 两者 | 当前 Caddy 内部 CA 的公共根证书 |
| `InstallCodexManagerClient.command` | macOS | 安装 hosts 和系统根证书，并验证 HTTPS |
| `InstallCodexManagerClient.cmd/.ps1` | Windows | 安装 hosts 和本机根证书，并验证 HTTPS |
| `CodexKeyTool.command` | macOS | 备份当前配置并切换到平台 Key |
| `RestoreCodexBackup.command` | macOS | 选择并恢复切换前配置 |
| `CodexKeyTool.cmd/.ps1` | Windows | 切换平台 Key，并支持恢复最近备份 |
| `CodexManager.config.toml` | Windows | 直接替换使用的预制 CodexManager Provider 配置 |

工具不需要安装 CC Switch、Python 或 Node.js。

## 平台 Key 工具详细说明

### Windows 使用方法

1. 将整个 `codex-key-tool` 文件夹复制到 Windows 电脑。
2. 双击 `CodexKeyTool.cmd`。
3. 确认 Codex App 已完全退出，点击 `Apply config`。
4. 启动 Codex App，选择 `Sign in another way -> API Key`。
5. 从 CodexManager 的“平台密钥”页面复制这台电脑对应的平台 Key，粘贴并继续。

Windows 版只依赖系统自带的 Windows PowerShell 和 WinForms。

### macOS 使用方法

1. 将整个 `codex-key-tool` 文件夹复制到 Mac。
2. 双击 `CodexKeyTool.command`；如果首次运行被系统拦截，在 Finder 中右键该文件并选择“打开”。
3. 输入该电脑对应的平台 Key。
4. 导入成功后，完全退出并重新打开 Codex App；如果使用 CLI，则重新启动 CLI。
5. 如需恢复，双击 `RestoreCodexBackup.command`，选择备份和恢复范围。

如果复制过程丢失了可执行权限，可在终端执行：

```bash
chmod +x CodexKeyTool.command RestoreCodexBackup.command
chmod +x InstallCodexManagerClient.command
```

## 修改范围

工具只会修改当前用户 `.codex` 目录下的：

- Windows：`%USERPROFILE%\.codex\auth.json`、`%USERPROFILE%\.codex\config.toml`
- macOS：`~/.codex/auth.json`、`~/.codex/config.toml`

CodexManager 地址已固定为：

```text
https://codexmanager.tools.home.arpa/v1
```

Windows 版会先备份原 `auth.json` 和 `config.toml`，清除当前登录缓存，再用包内 `CodexManager.config.toml` 直接替换当前 `config.toml`；平台 Key 只在 Codex App 官方 API Key 登录界面输入一次。旧配置可通过 `Restore latest` 恢复。macOS 版仍由 Key 工具写入平台 Key，并保留其他已有 TOML 配置。

## 备份与恢复

每次写入前，工具都会先备份已有的 `auth.json` 和 `config.toml`：

```text
Windows: %USERPROFILE%\.codex\backups\codex-key-tool\<时间戳>\
macOS:   ~/.codex/backups/codex-key-tool/<时间戳>/
```

Windows 版点击 `Restore latest` 可以恢复最近一次备份。macOS 双击
`RestoreCodexBackup.command` 后可以选择任意可用备份，并选择：

- `auth.json + config.toml`：推荐，完整恢复登录状态和 Provider 配置。
- 仅 `auth.json`：保留当前 `config.toml`；如果其中仍设置
  `model_provider = "cm"`，Codex App 仍会连接 CodexManager。

macOS 恢复工具执行写入前，会再备份一次当前的 `auth.json` 和
`config.toml`；如果恢复中途失败，会自动回滚到操作前状态。工具不会显示
备份中的 Key 或 Token。

如果 `auth.json` 或 `config.toml` 原本不存在，工具不会报错，而是直接创建；备份目录会写入相应的 `.absent` 标记。若写入中途失败，工具会自动恢复到写入前状态。

## 安全说明

- 平台 Key 不会作为命令行参数传递，也不会写入日志。
- 输入框默认隐藏 Key。
- Windows 版会尝试把 `auth.json` 的读取权限限制为当前用户、SYSTEM 和本机管理员；macOS 版会将配置、备份文件权限设为 `600`，目录设为 `700`。
- Codex CLI 本身需要从 `auth.json` 读取平台 Key，所以最终文件中仍会包含明文 Key；请为每台电脑创建独立平台 Key，泄露后直接在 CodexManager 中禁用或删除。
- 新的 `auth.json` 不会包含 Codex 账号的 `access_token`、`refresh_token` 或 ChatGPT 登录 Token，旧文件只会进入权限受限的本地备份；工具不会发起任何网络请求。
- Windows 的 `CodexKeyTool.cmd` 使用的 `ExecutionPolicy Bypass` 只作用于本次 PowerShell 进程，不会修改系统执行策略。
- 根证书是公开证书，只用于让客户端信任远端 Caddy 签发的局域网 HTTPS 证书；包内绝不包含对应私钥。
- 安装根证书会让该 CA 能为本机信任的 HTTPS 域名签发证书，因此只应在本人管理的电脑上安装，并通过可信渠道分发此文件夹。
