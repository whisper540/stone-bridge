# stone-bridge

B 通过两条出站 SSH 连接分别与 Ubuntu C、D 配对。随包携带 ssh、sshd 和 ssh-keygen。无需 A、VPN 配置或修改系统 SSH 服务。仅用于自有、互信的测试设备。首次试装请使用一次性普通账户和无敏感内容的测试目录。

## 安装包下载

正式版本提供 Windows x64 的 `.exe` 安装包和免安装 `.zip`，以及 Apple 芯片 Mac 的 `.dmg` 安装包。 [GitHub Releases](https://github.com/whisper540/stone-bridge/releases)

在 Actions 的 **Build installers** 页面点击 **Run workflow** 可以为指定分支手动打包。构建成功后，在该次运行的 **Artifacts** 下载两个平台的安装包。推送与项目版本一致的 `v<版本>` 标签后，两个平台均构建通过才会发布到 Releases。 [打包工作流](https://github.com/whisper540/stone-bridge/actions/workflows/installers.yml)

从 v0.1.20 起，stone-bridge 每次启动检查一次更新。发现新版后点击「立即升级」即可下载安装。升级会重启应用并断开反向隧道，服务器配置会保留。macOS 请先把应用从 DMG 拖到「应用程序」再打开。

Windows 免安装版从 v0.1.22 起支持原地升级。首次请解压新版 ZIP 后运行 `stone-bridge-Win64/stone-bridge.exe`。请将 `portable.marker` 和 `payload` 与程序保存在同一目录。后续升级会校验便携包签名，替换当前目录中的程序及 OpenSSH 组件。新版启动失败时恢复旧文件并重新打开旧版，服务器配置和排序沿用本机数据。

发布工作流使用仓库 Actions 密钥 `TAURI_SIGNING_PRIVATE_KEY` 和 `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` 签署更新包。后续发版须使用与应用内公钥匹配的同一签名密钥。GitHub Release 的 `latest.json` 分别列出 Windows 安装版、Windows 免安装版及 macOS 的更新包。

## 试装前

- Windows x64 安装包位于 src-tauri/target/release/bundle/nsis，未签名。Windows 和 macOS 均支持当前账户直接双击启动，包括管理员组成员。Windows 请勿选择「以管理员身份运行」，macOS 请勿通过 sudo 或 root 启动。首版不自动创建 B 的系统账户。用户名仅允许小写英文、数字、下划线和连字符，不能以连字符开头。
- C、D 需提供 Ubuntu 的 OpenSSH、bash、iproute2、util-linux、curl、python3、tar 和 xz-utils。管理员可使用 root 或可 sudo 的用户。使用私钥的非 root 管理员需免密码 sudo。请确保该服务器允许普通用户通过 SSH 转发回环端口且不会强制监听公网。
- AI 使用 VPS 普通账号登录 B，能够以 B 当前账户身份执行任意命令，读写其有权访问的文件，包括该账户自己的应用数据。C 和 D 分别配对，仍共享 B 的操作系统权限。不要把不互信的服务器接入同一账户。应用没有把命令限制在某个文件夹。断开不能撤回已执行的命令，也不能保证终止已脱离会话的后台作业。

## 首次使用

1. 在 B 点击「添加服务器」，输入 C 的登录信息和 AI 所在的普通账号。核对云平台控制台中同一主机密钥的 SHA256 指纹。指纹不符时取消。确认后部署，找不到普通账号时会单独询问是否创建。新建账号不含 AI 服务或登录凭据。
2. 等待「已连接」，复制命令交给对应服务器上的普通用户。该命令引用此用户家目录中的私钥。命令本身不含私钥。换到 D 重复上述步骤。
3. 点击「管理 C」或「管理 D」查询软件。勾选后点击「安装所选」，安装脚本会从软件发布方下载并执行代码。登录需在对应普通账号下完成。接管更新会安装用户目录版本，保留外部安装。卸载仅移除本应用管理的入口或包，部分版本文件可能保留。CloudCLI 使用云端回环端口 3001。本机会为每台服务器记住首次可用的端口，也可以手动设置首选端口。首选端口暂时不可用时，当次打开会换用另一个空闲端口。关闭网页不停止服务。
4. 先停止不需要的 CloudCLI 服务，再断开或撤销。退出应用会断开隧道，下次启动会恢复启用项。卸载前逐台解除授权，确认云端待清理项已消失。离线撤销会保留供重试的管理凭据。

## 故障定位

- 检查 B 到 VPS 的网络、云端转发策略、端口占用与普通用户家目录权限。VPN 切换可能影响 SSH 出站连通。
- 本机应用数据目录 com.stonebridge.desktop 下按配对 ID 保存 sshd.log 和 forward.log。不要分享整个目录。连接期间客户端私钥从系统凭据库临时写入该目录，正常断开时移除。本地主机密钥长期保存在账户目录。异常终止后可能有残留。
- 云端管理目录为 ~/.local/share/stone-bridge，日志为 task.log 和 web.log。授权文件位于 ~/.ssh/stone-bridge/<配对编号> 和 ~/.ssh/authorized_keys 的专用条目中。
- Windows 使用 Win32-OpenSSH 10.4.0.0p1 Preview。普通权限启动及登录仍需实机验证。如果失败，请保留日志，勿改成管理员账户运行。

## 从源码构建

安装 Node.js 22.12+、Rust stable 和本平台 Tauri 2 编译依赖。Windows 需要 MSVC C++ 工具与 Windows SDK。Apple 芯片 Mac 需要 Xcode 命令行工具。

~~~sh
npm ci
node scripts/payload.mjs
npm run build
cargo test --manifest-path src-tauri/Cargo.toml
npm run tauri -- build --bundles nsis
~~~

在 Apple 芯片 Mac 上，执行 `npm ci` 后运行 `bash scripts/package-macos.sh`。脚本下载并校验 OpenSSL 与 OpenSSH Portable，静态链接 OpenSSL，检查应用的动态库及系统版本要求，再执行本机 SSH 登录测试和 DMG 校验。CI 还会启动挂载后的应用。DMG 输出到 `artifacts/`，目前未经过 Apple 公证。根目录的 Python 旧草稿不参与构建。

## 待完成的实机验收

在两种 B 系统分别验证 C、D 复用和新建普通账号、登录身份、测试目录文件写入读回、断开一路后另一路继续、VPN 切换后恢复、离线撤销和旧密钥失效。逐项验证软件安装、失败重试、更新、卸载、后台任务恢复和 CloudCLI 的监听范围及停止。构建成功与离线单元测试不覆盖这些场景。



## 从 Office Bridge 升级

请先结束远程作业并退出旧版，避免两个进程争用同一端口和凭据。新用户使用 com.stonebridge.desktop 目录。首次启动发现旧版数据库时，继续使用 com.officebridge.desktop 目录和旧配对凭据，切勿清除该目录。原有云端软件和密钥仍保留在旧路径中。旧版自启动如已启用，请先在旧版关闭，再在新版启用。

在已连接的旧服务器卡片上点击「升级为 stone-bridge 回连命令」，重新验证管理员身份。升级只在目标普通账户下增加 SSH 配置和更新管理脚本，保留旧配置和私钥。完成后从卡片复制新命令。新配对自动采用主机名和全局递增序号，已有名称不会因重新连接而变化。主机名转为小写，非英文字母和数字转换为短横线，最长保留 20 个字符。重复或失败的部署可能跳号。

运行 bash scripts/test-alias.sh 可在临时目录模拟升级、重试和同名保护。

## 0.1.2 终端环境

进入目标服务器的「管理」页面。旧部署先选择「更新管理脚本」，使用该服务器管理员凭据验证一次。更新动作只替换已配对的普通账号目录下的 manager，不改回连别名、SSH 授权和设备密钥。新配对直接包含该功能。

「仅检测」比较真实非交互 SSH 进程继承的 PATH 和新 Bash 交互终端中的命令。它会执行已安装工具的 --version。普通账号下选择「检测并修复环境」会备份并更新 ~/.bashrc、~/.profile 及优先使用的 Bash 登录文件。脚本在 .bashrc 的非交互提前退出之前写入带标记的 PATH 配置。重复运行不会重复插入同一个配置块。符号链接、多硬链接、非本人文件和不完整标记会阻止写入。备份位于对应管理目录的 path-backup-* 文件夹，原终端需重新打开。自定义 Shell、另行覆盖 PATH 的用户脚本或系统策略可能需要人工调整。

修复不重装任何软件。只针对 Ubuntu Bash。安装和更新任务会自动设置相关路径，并在管理页通过新 SSH 请求复核。运行 bash scripts/test-env.sh 可使用模拟工具和临时用户目录进行离线验证。

## 0.1.3 云端普通账号密码

仅在确认新建用户时提供可选密码及二次确认，两栏留空则使用密钥。复用已有用户不会覆盖其密码。若创建时配对已完成而密码写入未确认，可在管理页单独处理。

管理页「设置 / 修改密码」执行管理员重设，无需普通用户旧密码。核对目标服务器和普通账号后输入并确认新密码，管理员使用密码或 SSH 私钥验证。使用非 root 管理员私钥时需要免密 sudo。仅支持有匹配配对公钥的本地普通账号。操作不依赖云端管理脚本升级，不更改 SSH 密码登录策略，不写入本机配置或管理任务日志。已存在的密钥继续有效。

测试运行 cargo test --manifest-path src-tauri/Cargo.toml 和 bash scripts/test-account.sh。后者只在模拟账号和模拟密码工具上运行。真实 Ubuntu 服务器的密码策略、sudo 和 PAM 仍需在测试账号上验证。

## 0.1.5 Claude Code native installation

Claude Code is installed in the paired Linux user's canonical `~/.local/bin/claude` and `~/.local/share/claude/versions/` locations. The private `~/.local/share/stone-bridge/claude-home` install and its launcher are no longer used. PATH setup prioritizes `~/.local/bin`. Existing server links can update the management script, then use **Repair Claude installation**. Repair runs Claude's supported `claude install` command through the currently working launcher, verifies the native launcher target and version, and checks `claude doctor` for the PATH, unknown install method, and broken launcher warnings. It preserves Claude authentication and settings. If the supported repair command is unavailable, it runs Anthropic's official installer as the paired user. Claude files under the user's home are preserved when removing the software entry unless stone-bridge recorded that it created a fresh native installation.

## 0.1.4 CloudCLI

CloudCLI 1.37.13 使用 HOST=127.0.0.1 和 --port 3001。旧版脚本传入了无效的 --host 选项，需在 CloudCLI 区域更新管理脚本。新版验证回环监听的进程和本地转发的 HTTP 首页，再打开浏览器。浏览器未打开时可复制本机地址。运行 bash scripts/test-web.sh 可检查启动参数和回环监听保护。


## 0.1.7 Ubuntu 22.04 远程桌面

进入服务器管理页，旧连接先更新管理脚本。单独勾选 Xfce + xrdp，点击安装所选，以该服务器管理员身份提交。系统服务由 systemd 在后台安装，任务日志可用 journalctl -u stone-bridge-rdp 查看。保留已有 .xsession 和自定义端口，端口冲突时停止安装。
安装前在云安全组及防火墙限制 TCP 3389 来源为自己的公网 IP。软件不代为开放端口。服务独立于 SSH 隧道，退出应用或解除桥接授权后仍可运行。管理员可用 sudo systemctl disable --now xrdp 关闭入口。
在 Windows 运行 mstsc，连接服务器地址的 3389 端口，选择 Xorg，使用普通用户及其系统密码。服务监听状态不代表外部网络已放行或登录已验证。

## 0.1.11 托盘状态灯

托盘保留 stone-bridge 应用图标。右上角的小圆灯显示反向隧道状态，红色表示未连接，绿色表示已连接，黄色表示正在连接或重连。多台服务器每 2 秒轮换小圆灯颜色，悬停可看各台状态。

## 云服务器硬件与资源

从 v0.1.24 起，管理页显示 CPU 型号和占用率、内存容量和占用率，以及各本地磁盘挂载点的容量和占用率。每次启动应用后，首次进入某台服务器的管理页会采样一次。页面打开且已有可复用的 SSH 管理通道时，每分钟刷新一次。断开或离开页面后会保留最后一次采样，用户仍可手动刷新。

已有服务器可在管理页用普通账号更新管理脚本。如果更新前已建立反向隧道，请重新建立隧道，以便当前 SSH 会话加载新版脚本。

## Windows 免安装版默认交付目录

Windows 免安装版默认交付目录为 `C:\Users\stone\WorkDir\test\stone-bridge\stone-bridge-Win64`。项目根目录的 `stone-bridge-Win64.zip` 对应本地交付包。日常启动入口是默认目录的 `stone-bridge.exe`。

Windows 上运行 `npm run portable:local` 可重新生成本地免安装包。若应用正在运行，命令会先更新 ZIP，保留正在运行的程序。

在 Windows 上发布时，先把版本号改动和源代码提交到 Git，然后退出本地免安装版并运行 `npm run release:windows`。该命令会核对版本号，用对应的已提交源码重新构建并替换本地 EXE 和 ZIP，校验 EXE 的版本后再推送分支和版本标签，触发 GitHub 打包。
