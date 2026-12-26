#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use base64::{
    engine::general_purpose::{STANDARD, STANDARD_NO_PAD},
    Engine,
};
use flate2::{write::GzEncoder, Compression};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    fs,
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream, ToSocketAddrs},
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Mutex,
    },
    thread,
    time::{Duration, Instant},
};
use tauri::Manager;
mod account;
mod aliases;
mod cloudcli;
mod tray;
mod updates;
#[cfg(windows)]
mod hostbridge;
#[cfg(windows)]
mod portable;
type Res<T> = Result<T, Box<dyn std::error::Error + Send + Sync>>;
static EXITING: AtomicBool = AtomicBool::new(false);
const CONNECTION_RETRY_INTERVAL: Duration = Duration::from_secs(30);
const PROBE_UPDATE_REQUIRED: &str =
    "等待更新管理脚本。请在管理页验证管理员身份，更新后将自动重连。";
const HARDWARE_UPDATE_REQUIRED: &str = "HARDWARE_MANAGER_UPDATE_REQUIRED";
#[derive(Clone, Serialize, Deserialize, Default)]
#[serde(default)]
struct Site {
    id: String,
    label: String,
    alias: String,
    custom_alias: String,
    host: String,
    port: u16,
    user: String,
    admin: String,
    pin: String,
    public: String,
    remote: u16,
    cloudcli_port: Option<u16>,
    enabled: bool,
    revoked: bool,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct Input {
    site: Site,
    password: String,
    user_password: String,
    identity: String,
    package_version: String,
    package_domain: String,
    create: bool,
    action: String,
    custom_alias: String,
    target_id: String,
    before: bool,
    local_port: Option<u16>,
}
struct Process(Child);
struct TemporaryKey(PathBuf);
struct TemporaryFolder(Option<PathBuf>);
impl Drop for TemporaryFolder {
    fn drop(&mut self) {
        if let Some(path) = self.0.take() {
            let _ = fs::remove_dir_all(path);
        }
    }
}
impl Drop for TemporaryKey {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}
impl Process {
    fn running(&mut self) -> bool {
        matches!(self.0.try_wait(), Ok(None))
    }
}
// On Windows sshd runs as SYSTEM in session 0 (the host bridge), so remote
// commands never open a console window on the user's desktop.
#[cfg(windows)]
struct Daemon(String);
#[cfg(windows)]
impl Daemon {
    fn running(&mut self) -> bool {
        hostbridge::running(&self.0)
    }
}
#[cfg(not(windows))]
type Daemon = Process;
impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
#[derive(Default)]
struct Link {
    tunnel: Option<Process>,
    replies: Option<mpsc::Receiver<String>>,
    daemon: Option<Daemon>,
    web: Option<Process>,
    web_port: u16,
    web_requested: bool,
    web_retry: Option<Instant>,
    web_error: Option<String>,
    message: String,
    retry: Option<Instant>,
    verified: bool,
    connection_work_scheduled: bool,
}
impl Link {
    fn stop(&mut self) {
        self.tunnel = None;
        self.replies = None;
        self.daemon = None;
        self.verified = false;
        self.retry = None;
    }
    fn alive(&mut self) -> bool {
        self.tunnel.as_mut().is_some_and(|p| p.running())
            && self.daemon.as_mut().is_some_and(|p| p.running())
    }
    fn reverse_retry_due(&mut self, enabled: bool, now: Instant) -> bool {
        enabled && self.retry.is_none_or(|due| now >= due) && !self.alive()
    }
}
struct Core {
    root: PathBuf,
    bin: PathBuf,
    user: String,
    standard: bool,
    links: Mutex<HashMap<String, Arc<LinkSlot>>>,
}
#[derive(Default)]
struct LinkSlot {
    state: Mutex<Link>,
    verified: AtomicBool,
    shared: AtomicBool,
}
impl std::ops::Deref for LinkSlot {
    type Target = Mutex<Link>;
    fn deref(&self) -> &Self::Target {
        &self.state
    }
}
fn command(path: impl AsRef<Path>) -> Command {
    let mut cmd = Command::new(path.as_ref());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000);
    }
    cmd
}
fn run(c: &mut Command) -> Res<String> {
    let out = c.stdin(Stdio::null()).output()?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr)
            .trim()
            .to_string()
            .into());
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}
// Drain both SSH output streams before waiting for the remote channel to close.
fn command_channel(session: &ssh2::Session) -> Res<ssh2::Channel> {
    let mut ch = session.channel_session()?;
    ch.handle_extended_data(ssh2::ExtendedData::Merge)?;
    Ok(ch)
}
fn finish_command(ch: &mut ssh2::Channel) -> Res<(String, i32)> {
    let mut output = Vec::new();
    ch.read_to_end(&mut output)?;
    ch.wait_eof()?;
    ch.wait_close()?;
    Ok((
        String::from_utf8_lossy(&output).into_owned(),
        ch.exit_status()?,
    ))
}
fn checked(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 32
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
        && !s.starts_with('-')
}
fn valid_node_release(value: &str) -> bool {
    value.strip_prefix('v').is_some_and(|version| {
        let parts: Vec<_> = version.split('.').collect();
        parts.len() == 3
            && parts.iter().all(|part| {
                (1..=3).contains(&part.len()) && part.bytes().all(|byte| byte.is_ascii_digit())
            })
    })
}
fn validate(s: &Site) -> Res<()> {
    if !checked(&s.id)
        || !checked(&s.user)
        || !checked(&s.admin)
        || s.user == s.admin
        || s.user == "root"
        || s.host.is_empty()
        || s.host.starts_with('-')
        || s.host.len() > 253
        || !s
            .host
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b".-:".contains(&c))
        || s.port == 0
        || s.remote < 1024
    {
        return Err("检查地址、端口和账号，普通账号不能使用 root 或与管理员相同".into());
    }
    Ok(())
}
fn free_port() -> Res<u16> {
    Ok(TcpListener::bind("127.0.0.1:0")?.local_addr()?.port())
}
fn vault(id: &str) -> Res<keyring::Entry> {
    Ok(keyring::Entry::new(
        if id.starts_with("ob-") {
            "OfficeBridge"
        } else {
            "stone-bridge"
        },
        id,
    )?)
}
fn panel_vault(id: &str) -> keyring::Result<keyring::Entry> {
    keyring::Entry::new("stone-bridge-3x-ui", id)
}
fn read_cached_panel(id: &str) -> Res<Value> {
    match panel_vault(id)?.get_password() {
        Ok(info) => serde_json::from_str(&info).map_err(|_| "无法读取本机的连接信息缓存".into()),
        Err(keyring::Error::NoEntry) => Ok(Value::Null),
        Err(error) => Err(error.into()),
    }
}
fn clear_cached_panel(id: &str) -> keyring::Result<()> {
    match panel_vault(id)?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(error) => Err(error),
    }
}
fn cache_panel_domain(id: &str, report: &str) {
    let Some((_, log)) = report.split_once("\nLOG\n") else { return };
    let Some(domain) = log.lines().rev().find_map(|line| {
        let (domain, _) = line.strip_prefix("域名 HTTPS 已启用 · ")?.split_once(" · 面板端口 ")?;
        valid_panel_domain(domain).then_some(domain)
    }) else { return };
    if let Ok(Value::Object(mut info)) = read_cached_panel(id) {
        if info.get("domain").and_then(Value::as_str) != Some(domain) {
            info.insert("domain".to_owned(), json!(domain));
            let _ = panel_vault(id).and_then(|entry| entry.set_password(&Value::Object(info).to_string()));
        }
    }
}
fn pair(host: &Site) -> Res<(ssh2::Session, String, String)> {
    let addr = (host.host.as_str(), host.port)
        .to_socket_addrs()?
        .next()
        .ok_or("无法解析地址")?;
    let mut session = ssh2::Session::new()?;
    session.set_timeout(18000);
    session.set_tcp_stream(TcpStream::connect_timeout(&addr, Duration::from_secs(9))?);
    session.handshake()?;
    let (key, _) = session.host_key().ok_or("服务器没有主机密钥")?;
    let n = u32::from_be_bytes(key.get(..4).ok_or("无效主机密钥")?.try_into()?) as usize;
    let alg = std::str::from_utf8(key.get(4..4 + n).ok_or("无效主机密钥")?)?;
    let line = format!("{} {}", alg, STANDARD.encode(key));
    let print = format!("SHA256:{}", STANDARD_NO_PAD.encode(Sha256::digest(key)));
    Ok((session, print, line))
}
fn valid_xui_version(version: &str) -> bool {
    version.len() <= 32
        && version.strip_prefix('v').is_some_and(|numbers| {
            let parts = numbers.split('.');
            parts.clone().count() == 3
                && parts.into_iter().all(|part| {
                    !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit())
                })
        })
}

fn valid_panel_domain(domain: &str) -> bool {
    domain.len() <= 253
        && domain.rsplit_once('.').is_some_and(|(_, suffix)| {
            suffix.len() >= 2 && suffix.bytes().any(|byte| byte.is_ascii_lowercase())
        })
        && domain.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label.bytes().all(|byte| {
                    byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-'
                })
        })
}

fn shell(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}
fn pubkey(s: &str) -> Res<String> {
    let mut it = s.split_whitespace();
    if it.next() != Some("ssh-ed25519") {
        return Err("需要 ED25519 公钥".into());
    }
    let data = it.next().ok_or("缺少公钥")?;
    let raw = STANDARD.decode(data)?;
    if raw.len() != 51 || !raw.starts_with(b"\0\0\0\x0bssh-ed25519\0\0\0\x20") {
        return Err("公钥无效".into());
    }
    Ok(format!("ssh-ed25519 {data}"))
}
impl Core {
    fn db(&self) -> Res<Connection> {
        let db = Connection::open(self.root.join("bridge.sqlite"))?;
        db.busy_timeout(Duration::from_secs(5))?;
        Ok(db)
    }
    fn init_db(&self) -> Res<()> {
        self.db()?.execute_batch(
            "CREATE TABLE IF NOT EXISTS sites(id TEXT PRIMARY KEY,data TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS software_cache(id TEXT PRIMARY KEY, report TEXT NOT NULL, checked_at INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS site_order(id TEXT PRIMARY KEY, position INTEGER NOT NULL);",
        )?;
        Ok(())
    }
    fn ordered_sites(db: &Connection) -> Res<Vec<Site>> {
        let mut stmt = db.prepare(
            "SELECT sites.data FROM sites LEFT JOIN site_order ON site_order.id = sites.id
             ORDER BY site_order.position IS NULL, site_order.position, sites.rowid",
        )?;
        let mut r = Vec::new();
        for row in stmt.query_map([], |r| r.get::<_, String>(0))? {
            r.push(serde_json::from_str(&row?)?)
        }
        Ok(r)
    }
    fn sites(&self) -> Res<Vec<Site>> {
        Self::ordered_sites(&self.db()?)
    }
    fn move_site(&self, id: &str, target_id: &str, before: bool) -> Res<()> {
        if id == target_id {
            return Ok(());
        }
        let mut db = self.db()?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let mut sites = Self::ordered_sites(&tx)?;
        let from = sites.iter().position(|site| site.id == id).ok_or("找不到要移动的服务器")?;
        let site = sites.remove(from);
        let target = sites.iter().position(|site| site.id == target_id).ok_or("找不到目标服务器")?;
        sites.insert(target + usize::from(!before), site);
        {
            let mut write = tx.prepare(
                "INSERT INTO site_order(id, position) VALUES (?1, ?2)
                 ON CONFLICT(id) DO UPDATE SET position = excluded.position",
            )?;
            for (position, site) in sites.iter().enumerate() {
                write.execute(rusqlite::params![site.id, position as i64])?;
            }
        }
        tx.commit()?;
        Ok(())
    }
    fn save(&self, s: &Site) -> Res<()> {
        self.db()?.execute(
            "INSERT INTO sites VALUES(?1,?2) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
            rusqlite::params![s.id, serde_json::to_string(s)?],
        )?;
        Ok(())
    }
    fn link(&self, id: &str) -> Arc<LinkSlot> {
        self.links
            .lock()
            .unwrap()
            .entry(id.to_owned())
            .or_default()
            .clone()
    }
    fn tool(&self, name: &str) -> PathBuf {
        self.bin
            .join(format!("{name}{}", std::env::consts::EXE_SUFFIX))
    }
    fn dir(&self, s: &Site) -> PathBuf {
        self.root.join(&s.id)
    }
    fn generate(&self, path: &Path) -> Res<String> {
        if !path.exists() {
            run(command(self.tool("ssh-keygen"))
                .args(["-q", "-t", "ed25519", "-N", "", "-f"])
                .arg(path))?;
        }
        pubkey(&fs::read_to_string(path.with_extension("pub"))?)
    }
    fn prepare(&self, input: Input, mode: &str) -> Res<Value> {
        account::validate_change(mode, input.create, &input.user_password)?;
        let mut s = input.site;
        validate(&s)?;
        if !self.standard || !checked(&self.user) {
            return Err(
                "请以非提权方式运行应用，账户名请使用小写英文、数字、短横线或下划线".into(),
            );
        }
        let (session, pin, line) = pair(&s)?;
        if pin != s.pin {
            return Err("SSH 主机指纹不匹配，请重新核验".into());
        }
        let direct_refresh = mode == "refresh-user";
        let login = if direct_refresh { &s.user } else { &s.admin };
        if input.identity.is_empty() {
            session.userauth_password(login, &input.password)?
        } else {
            session.userauth_pubkey_file(
                login,
                None,
                Path::new(&input.identity),
                Some(&input.password),
            )?
        }
        if mode == "set_password" {
            account::set(
                &session,
                &s,
                &input.identity,
                &input.password,
                &input.user_password,
            )?;
            return Ok(json!({"changed":true}));
        }
        let sudo = if direct_refresh || s.admin == "root" {
            ""
        } else if input.identity.is_empty() {
            "sudo -S -p '' "
        } else {
            "sudo -n "
        };
        if matches!(mode, "rdp_install" | "browser_package" | "system_package") {
            let (body, expected, task) = if mode == "rdp_install" {
                (include_str!("rdp.sh"), "RDP_STARTED", "桌面安装")
            } else if mode == "system_package" {
                match input.action.as_str() {
                    "ubuntu-update" | "xui-remove" | "xui-info"
                        if input.package_version.is_empty() && input.package_domain.is_empty() => {}
                    "xui-install" if input.package_domain.is_empty()
                        && (input.package_version.is_empty() || valid_xui_version(&input.package_version)) => {}
                    "xui-domain" if input.package_version.is_empty()
                        && valid_panel_domain(&input.package_domain) => {}
                    _ => return Err("系统软件操作、3x-ui 版本号或域名无效".into()),
                }
                (include_str!("system-packages.sh"), "SYSTEM_STARTED", "系统软件任务")
            } else {
                if !matches!(input.action.as_str(), "install" | "update" | "remove") {
                    return Err("不支持的浏览器操作".into());
                }
                (include_str!("browser.sh"), "BROWSER_STARTED", "浏览器任务")
            };
            let (brand, key_id) = if s.id.starts_with("ob-") {
                ("office-bridge", &s.id)
            } else {
                ("stone-bridge", &s.alias)
            };
            if !checked(key_id) {
                return Err("配对别名无效".into());
            }
            let mut ch = command_channel(&session)?;
            let script = shell(&body.replace('\r', ""));
            let public = shell(&pubkey(&s.public)?);
            let action = shell(&input.action);
            let version = shell(&input.package_version);
            let domain = shell(&input.package_domain);
            ch.exec(&format!(
                "{sudo}/bin/bash -c {script} bridge {} {brand} {key_id} {public} {action} {version} {domain}",
                s.user
            ))?;
            if !sudo.is_empty() && input.identity.is_empty() {
                writeln!(ch, "{}", input.password)?;
            }
            ch.send_eof()?;
            let (out, status) = finish_command(&mut ch)?;
            if mode == "system_package" && input.action == "xui-info" {
                if status == 0 {
                    if let Some(record) = out.lines().find_map(|line| line.strip_prefix("XUI_INFO ")) {
                        let mut info: serde_json::Map<String, Value> = serde_json::from_str(record)
                            .map_err(|_| "无法解析 3x-ui 安装记录")?;
                        let saved = panel_vault(&s.id).and_then(|entry| entry.set_password(record)).is_ok();
                        info.insert("cacheSaved".to_owned(), json!(saved));
                        return Ok(Value::Object(info));
                    }
                }
                return Err("无法读取 3x-ui 安装记录。请检查管理员权限和面板安装状态。".into());
            }
            if status != 0 || !out.lines().any(|line| line == expected) {
                return Err(format!("未启动{task}。{out}").into());
            }
            return Ok(json!(format!("已提交{task}，请查看下方任务日志。")));
        }
        let mut compressed_manager = GzEncoder::new(Vec::new(), Compression::default());
        compressed_manager.write_all(include_str!("manager.sh").replace('\r', "").as_bytes())?;
        let manager = STANDARD.encode(compressed_manager.finish()?);
        if matches!(mode, "upgrade" | "refresh" | "refresh-user") {
            if (mode == "upgrade" && !s.alias.is_empty()) || s.revoked {
                return Err("该连接无需升级".into());
            }
            let (brand, alias) = if mode == "upgrade" {
                ("office-bridge", self.reserve_name(&s.id)?)
            } else if s.id.starts_with("ob-") {
                ("office-bridge", s.id.clone())
            } else {
                ("stone-bridge", s.alias.clone())
            };
            if !checked(&alias) {
                return Err("无效别名".into());
            }
            let (body, arg1, arg2, expected) = if mode != "upgrade" {
                (
                    include_str!("refresh.sh"),
                    brand,
                    &alias,
                    "MANAGER_UPDATED".to_owned(),
                )
            } else {
                (
                    include_str!("upgrade.sh"),
                    s.id.as_str(),
                    &alias,
                    format!("ALIAS {alias}"),
                )
            };
            let script = STANDARD.encode(body.replace('\r', ""));
            let mut ch = command_channel(&session)?;
            let refresh_flag = if direct_refresh { "--current-user " } else { "" };
            ch.exec(&format!("{sudo}bash -c 'echo {script} | base64 -d | bash -s -- \"$@\"' bridge {refresh_flag}{} {} {} {} {}",s.user,arg1,arg2,manager,shell(&pubkey(&s.public)?)))?;
            if !sudo.is_empty() && input.identity.is_empty() {
                writeln!(ch, "{}", input.password)?;
            }
            ch.send_eof()?;
            let (out, status) = finish_command(&mut ch)?;
            if status != 0 || !out.lines().any(|v| v == expected) {
                return Err(format!("升级失败，保留原命令 {out}").into());
            }
            if mode != "upgrade" {
                return Ok(json!("管理脚本已更新"));
            }
            s.alias = alias;
            self.save(&s)?;
            return Ok(json!(s.login_command()));
        }
        if !input.create {
            let mut check = command_channel(&session)?;
            check.exec(&format!("getent passwd {} >/dev/null", s.user))?;
            check.send_eof()?;
            let (output, status) = finish_command(&mut check)?;
            if status == 2 {
                return Ok(json!({"missing":true}));
            }
            if status != 0 {
                return Err(format!("检查普通用户失败 {output}").into());
            }
        }
        // A name chosen when adding the server becomes the pairing folder
        // itself, so the server keeps a single directory for it.
        let wanted = input.custom_alias.trim().to_ascii_lowercase();
        if !wanted.is_empty() && !checked(&wanted) {
            return Err("回连名称最多 32 个字符，仅支持英文字母、数字、短横线和下划线，并且不能以短横线开头".into());
        }
        s.id = format!("sb-{}", &uuid::Uuid::new_v4().simple().to_string()[..16]);
        let dir = self.dir(&s);
        fs::create_dir(&dir)?;
        // Remove the local folder again if pairing does not finish.
        let mut unfinished = TemporaryFolder(Some(dir.clone()));
        let public = self.generate(&dir.join("client"))?;
        let private = fs::read_to_string(dir.join("client"))?;
        fs::remove_file(dir.join("client"))?;
        let host = self.generate(&dir.join("host"))?;
        let script = STANDARD.encode(include_str!("setup.sh").replace('\r', ""));
        s.alias = if wanted.is_empty() {
            self.reserve_name(&s.id)?
        } else {
            wanted
        };
        s.custom_alias.clear();
        let mut ch = command_channel(&session)?;
        let args = format!(
            "{} {} {} {} {} {} {} \"$SSH_CONNECTION\" {}",
            s.user,
            s.alias,
            s.remote,
            self.user,
            shell(&public),
            shell(&host),
            if input.create { "yes" } else { "no" },
            manager
        );
        let cmd =
            format!("{sudo}bash -c 'echo {script} | base64 -d | bash -s -- \"$@\"' bridge {args}");
        ch.exec(&cmd)?;
        if !sudo.is_empty() && input.identity.is_empty() {
            writeln!(ch, "{}", input.password)?;
        }
        ch.send_eof()?;
        let (stdout, status) = finish_command(&mut ch)?;
        if status != 0 {
            return Err(format!("部署失败 {stdout}").into());
        }
        if stdout.lines().any(|x| x == "NEED_USER") {
            return Ok(json!({"missing":true}));
        }
        s.public = pubkey(
            stdout
                .lines()
                .find_map(|x| x.strip_prefix("DEVICE "))
                .ok_or("未取得普通用户的设备公钥")?,
        )?;
        fs::write(dir.join("known"), format!("{} {line}\n", s.id))?;
        vault(&s.id)?.set_password(&private)?;
        s.enabled = false;
        s.revoked = false;
        self.save(&s)?;
        unfinished.0 = None;
        if !input.user_password.is_empty() {
            if !stdout.lines().any(|line| line == "SB_CREATED") {
                return Ok(
                    json!({"id":s.id,"warning":"已配对，但未确认账号是本次创建的，未改密码。请在管理页核对。"}),
                );
            }
            if let Err(e) = account::set(
                &session,
                &s,
                &input.identity,
                &input.password,
                &input.user_password,
            ) {
                return Ok(
                    json!({"id":s.id,"warning":format!("账号已创建并配对。{e}。请在管理页单独设置密码。")}),
                );
            }
        }
        Ok(json!({"id":s.id}))
    }
    fn ssh(&self, s: &Site) -> Res<Command> {
        let dir = self.dir(s);
        let mut c = command(self.tool("ssh"));
        c.current_dir(&dir).args([
            "-F",
            if cfg!(windows) { "NUL" } else { "/dev/null" },
            "-T",
            "-o",
            "BatchMode=yes",
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            "ConnectTimeout=8",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            "UserKnownHostsFile=known",
            "-o",
            "GlobalKnownHostsFile=none",
            "-o",
            &format!("HostKeyAlias={}", s.id),
            "-o",
            "ServerAliveInterval=20",
            "-o",
            "ServerAliveCountMax=2",
            "-i",
            "client",
            "-p",
            &s.port.to_string(),
            "-l",
            &s.user,
        ]);
        Ok(c)
    }
    fn remote(&self, s: &Site, action: &str) -> Res<String> {
        let mut ssh = self.ssh(s)?;
        ssh.args([&s.host, action]);
        if action == "hardware-status" {
            let out = ssh.stdin(Stdio::null()).output()?;
            return match out.status.code() {
                Some(0) => Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned()),
                Some(126) => Err(HARDWARE_UPDATE_REQUIRED.into()),
                _ => {
                    let error = String::from_utf8_lossy(&out.stderr).trim().to_owned();
                    if error.is_empty() {
                        Err(format!("读取服务器状态失败（{}）", out.status).into())
                    } else {
                        Err(error.into())
                    }
                }
            };
        }
        run(&mut ssh)
    }
    fn remote_on_link(&self, s: &Site, link: &mut Link, action: &str) -> Res<String> {
        if !link.alive() || link.replies.is_none() {
            return self.remote(s, action);
        }
        self.remote_on_shared_link(link, action)
    }
    fn remote_on_shared_link(&self, link: &mut Link, action: &str) -> Res<String> {
        let response: Res<(i32, String)> = (|| {
            let input = link
                .tunnel
                .as_mut()
                .and_then(|p| p.0.stdin.as_mut())
                .ok_or("SSH 管理通道已关闭")?;
            writeln!(input, "{action}")?;
            input.flush()?;
            let response = link
                .replies
                .as_ref()
                .unwrap()
                .recv_timeout(Duration::from_secs(150))?;
            let (code, encoded) = response
                .trim_end_matches(['\r', '\n'])
                .strip_prefix("SB_RESULT ")
                .and_then(|line| line.split_once(' '))
                .ok_or("SSH 管理通道返回无效响应")?;
            Ok((
                code.parse()?,
                String::from_utf8_lossy(&STANDARD.decode(encoded)?)
                    .trim()
                    .to_owned(),
            ))
        })();
        match response {
            Ok((0, output)) => Ok(output),
            Ok((126, _)) if action == "hardware-status" => Err(HARDWARE_UPDATE_REQUIRED.into()),
            Ok((code, output)) if output.is_empty() => {
                Err(format!("云端操作失败（{code}）").into())
            }
            Ok((_, output)) => Err(output.into()),
            Err(error) => {
                link.stop();
                Err(format!("SSH 管理通道中断，未自动重发操作。{error}").into())
            }
        }
    }
    fn connect(&self, s: &Site, l: &mut Link) -> Res<()> {
        l.stop();
        // Windows needs one administrator approval per start. Until then the
        // reverse tunnel is not opened. Checked first, so waiting costs nothing.
        #[cfg(windows)]
        let (local, nonce) = hostbridge::port(self.bridge_sites(s), &s.id)
            .map_err(|reason| format!("后台 SSH 未就绪：{reason}"))?;
        let dir = self.dir(s);
        restore_key(&dir, &s.id)?;
        if cfg!(windows) {
            match self.remote(s, "probe-method") {
                Ok(value) if value == "PROBE_TRANSPORT_V1" => {}
                Ok(_) => return Err(PROBE_UPDATE_REQUIRED.into()),
                Err(e) if e.to_string().is_empty() => return Err(PROBE_UPDATE_REQUIRED.into()),
                Err(e) => return Err(e),
            }
        }
        #[cfg(windows)]
        let daemon = Daemon(nonce);
        #[cfg(not(windows))]
        let local = free_port()?;
        #[cfg(not(windows))]
        let daemon = {
            let config = dir.join("sshd_config");
            let base = dir.to_string_lossy().replace('\\', "/");
            if base.contains(['\n', '\r', '"', '%']) {
                return Err("本机目录包含不支持的字符".into());
            }
            fs::write(dir.join("allowed"), format!("{}\n", pubkey(&s.public)?))?;
            let mut conf=format!("Port {local}\nListenAddress 127.0.0.1\nHostKey \"{base}/host\"\nAuthorizedKeysFile \"{base}/allowed\"\nPidFile \"{base}/pid\"\nAllowUsers {}\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nAuthenticationMethods publickey\nDisableForwarding yes\nPermitUserEnvironment no\nSubsystem sftp internal-sftp\n",self.user);
            if cfg!(target_os = "macos") {
                conf += &format!(
                    "SshdSessionPath \"{}\"\nSshdAuthPath \"{}\"\n",
                    self.tool("sshd-session").display(),
                    self.tool("sshd-auth").display()
                );
            }
            fs::write(&config, conf)?;
            run(command(self.tool("sshd")).arg("-t").arg("-f").arg(&config))?;
            let log = fs::File::create(dir.join("sshd.log"))?;
            Process(
                command(self.tool("sshd"))
                    .args(["-D", "-e", "-f"])
                    .arg(config)
                    .stderr(log)
                    .stdin(Stdio::null())
                    .spawn()?,
            )
        };
        l.daemon = Some(daemon);
        let mut tunnel = self.ssh(s)?;
        let shared = self
            .remote(s, "session-capability")
            .is_ok_and(|out| out == "SB_SESSION_V1");
        if !shared {
            tunnel.arg("-N");
        }
        tunnel
            .args([
                "-o",
                "ExitOnForwardFailure=yes",
                "-R",
                &format!("127.0.0.1:{}:127.0.0.1:{local}", s.remote),
                &s.host,
            ])
            .stderr(fs::File::create(dir.join("forward.log"))?);
        if shared {
            tunnel
                .arg("bridge-session")
                .stdin(Stdio::piped())
                .stdout(Stdio::piped());
        } else {
            tunnel.stdin(Stdio::null());
        }
        let mut process = Process(tunnel.spawn()?);
        if shared {
            let stdout = process.0.stdout.take().ok_or("缺少 SSH 管理通道输出")?;
            let (send, receive) = mpsc::channel();
            thread::spawn(move || {
                let mut reader = BufReader::new(stdout);
                loop {
                    let mut line = String::new();
                    match (&mut reader).take(400_000).read_line(&mut line) {
                        Ok(0) | Err(_) => break,
                        Ok(_) if !line.ends_with('\n') => break,
                        Ok(_) => {
                            if send.send(line).is_err() {
                                break;
                            }
                        }
                    }
                }
            });
            if receive.recv_timeout(Duration::from_secs(15))?.trim() != "SB_SESSION_V1" {
                return Err("SSH 管理通道未就绪".into());
            }
            l.replies = Some(receive);
        } else {
            thread::sleep(Duration::from_millis(1200));
        }
        l.tunnel = Some(process);
        if !l.alive() {
            return Err(format!(
                "启动失败 {} {}",
                tail(&dir.join("sshd.log")),
                tail(&dir.join("forward.log"))
            )
            .into());
        }
        let probe_action = if cfg!(windows) {
            "probe-transport"
        } else {
            "probe"
        };
        let result = self.remote_on_link(s, l, probe_action)?;
        if !l.alive() || result.rsplit('\\').next().unwrap_or("").to_lowercase() != self.user {
            return Err("回连账户验证失败".into());
        }
        l.message = format!("已验证 · {result}");
        l.verified = true;
        Ok(())
    }
    // Every enabled server, so one administrator approval covers them all.
    #[cfg(windows)]
    fn bridge_sites(&self, current: &Site) -> Vec<hostbridge::SiteKey> {
        let mut sites: Vec<Site> = self
            .sites()
            .unwrap_or_default()
            .into_iter()
            .filter(|site| site.enabled && !site.revoked && site.id != current.id)
            .collect();
        sites.insert(0, current.clone());
        sites
            .iter()
            .filter(|site| validate(site).is_ok())
            .filter_map(|site| {
                Some(hostbridge::SiteKey {
                    id: site.id.clone(),
                    host_key: fs::read_to_string(self.dir(site).join("host")).ok()?,
                    public_key: pubkey(&site.public).ok()?,
                })
            })
            .collect()
    }
}
fn web_ready(port: u16) -> bool {
    let Ok(mut stream) = TcpStream::connect(("127.0.0.1", port)) else {
        return false;
    };
    if stream
        .set_read_timeout(Some(Duration::from_secs(2)))
        .is_err()
    {
        return false;
    }
    if write!(
        stream,
        "GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nConnection: close\r\n\r\n"
    )
    .is_err()
    {
        return false;
    }
    let mut header = [0u8; 12];
    stream.read_exact(&mut header).is_ok()
        && (header.starts_with(b"HTTP/1.1 ") || header.starts_with(b"HTTP/1.0 "))
        && matches!(header[9], b'2' | b'3')
}
fn tail(path: &Path) -> String {
    fs::read_to_string(path)
        .unwrap_or_default()
        .lines()
        .rev()
        .take(3)
        .collect::<Vec<_>>()
        .join(" ")
}
fn restore_key(dir: &Path, id: &str) -> Res<()> {
    let key = vault(id)?.get_password()?;
    let path = dir.join("client");
    if path.exists() {
        fs::remove_file(&path)?;
    }
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(&path)?.write_all(key.as_bytes())?;
    Ok(())
}

impl Core {
    fn link_status(&self, s: &Site) -> (bool, String, bool) {
        let link = self.link(&s.id);
        let status = if let Ok(mut l) = link.try_lock() {
            let verified = s.enabled && !s.revoked && l.verified && l.alive();
            let shared = verified && l.replies.is_some();
            link.shared.store(shared, Ordering::Relaxed);
            link.verified.store(verified, Ordering::Relaxed);
            (verified, l.message.clone(), shared)
        } else {
            let verified = s.enabled && !s.revoked && link.verified.load(Ordering::Relaxed);
            (verified, "处理中…".into(), verified && link.shared.load(Ordering::Relaxed))
        };
        status
    }
    fn connection_event(&self, s: &Site, event: &str) {
        let path = self.dir(s).join("connections.log");
        if path.metadata().is_ok_and(|m| m.len() >= 512 * 1024) {
            let _ = fs::rename(&path, path.with_extension("log.old"));
        }
        if let Ok(mut log) = fs::OpenOptions::new().create(true).append(true).open(path) {
            let time = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs();
            let _ = writeln!(log, "{time} {event}");
        }
    }
    fn reconnect(&self, s: &Site, l: &mut Link) {
        // While the administrator approval or the host bridge install is still
        // running, retry on every pass without logging, so the tunnel opens as
        // soon as the bridge is ready instead of after the 30-second interval.
        #[cfg(windows)]
        let waiting = hostbridge::installing;
        #[cfg(not(windows))]
        let waiting = || false;
        if !waiting() {
            self.connection_event(s, if l.verified { "reverse lost; reconnecting" } else { "opening reverse" });
        }
        self.link(&s.id).verified.store(false, Ordering::Relaxed);
        if let Err(e) = self.connect(s, l) {
            let _ = self.clear(s, l);
            if waiting() {
                l.message = e.to_string();
                l.retry = None;
            } else {
                l.message = format!("{e} · {} 秒后重试", CONNECTION_RETRY_INTERVAL.as_secs());
                self.connection_event(s, "reverse failed; retry in 30s");
                l.retry = Some(Instant::now() + CONNECTION_RETRY_INTERVAL);
            }
        } else {
            self.connection_event(s, "reverse connected");
            l.resume_cloudcli_after_reverse();
        }
        let link = self.link(&s.id);
        link.shared.store(l.verified && l.replies.is_some(), Ordering::Relaxed);
        link.verified.store(l.verified, Ordering::Relaxed);
    }
    fn maintain_connections(&self, s: &mut Site, state: &mut Link) {
        if state.reverse_retry_due(s.enabled, Instant::now()) {
            self.reconnect(s, state);
        }
        if state.cloudcli_check_due(s.enabled, Instant::now()) {
            self.maintain_cloudcli(s, state);
        }
    }
    fn clear(&self, s: &Site, l: &mut Link) -> Res<()> {
        l.stop();
        l.message = "已断开".into();
        for name in ["allowed", "client"] {
            let p = self.dir(s).join(name);
            if p.exists() {
                fs::remove_file(p)?;
            }
        }
        Ok(())
    }
    fn remove_local_site(&self, s: &Site, dir: &Path) -> Res<()> {
        clear_cached_panel(&s.id)?;
        match vault(&s.id)?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => {}
            Err(error) => return Err(error.into()),
        }
        match fs::remove_dir_all(dir) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
        let mut db = self.db()?;
        let tx = db.transaction()?;
        tx.execute("DELETE FROM sites WHERE id=?1", [&s.id])?;
        tx.execute("DELETE FROM software_cache WHERE id=?1", [&s.id])?;
        tx.execute("DELETE FROM site_order WHERE id=?1", [&s.id])?;
        tx.commit()?;
        Ok(())
    }
    fn dispatch(&self, op: &str, input: Input) -> Res<Value> {
        if op == "list" {
            let mut rows = vec![];
            for s in self.sites()? {
                let (verified, message, shared) = self.link_status(&s);
                rows.push(json!({"site":s,"message":message,"verified":verified,"shared":shared,"command":s.login_command()}));
            }
            return Ok(
                json!({"sites":rows,"user":self.user,"standard":self.standard&&checked(&self.user),"ready":(["ssh","sshd","ssh-keygen"].iter().all(|n|self.tool(n).is_file()))}),
            );
        }
        if op == "fingerprint" {
            validate(&input.site)?;
            return Ok(json!(pair(&input.site)?.1));
        }
        if op == "prepare" {
            return self.prepare(input, "prepare");
        }
        if op == "move-site" {
            self.move_site(&input.site.id, &input.target_id, input.before)?;
            return Ok(Value::Null);
        }
        if op == "all" {
            for s in self.sites()? {
                self.dispatch(
                    "stop",
                    Input {
                        site: s,
                        ..Default::default()
                    },
                )?;
            }
            return Ok(Value::Null);
        }
        let link = self.link(&input.site.id);
        if op == "cloudcli-forward-status" {
            return Ok(link.try_lock().ok().map_or(Value::Null, |mut state| {
                state.cloudcli_status(input.site.cloudcli_port)
            }));
        }
        let mut l = if op == "hardware-live" {
            let Ok(state) = link.try_lock() else { return Ok(Value::Null) };
            state
        } else {
            link.lock().unwrap()
        };
        let mut s = self
            .sites()?
            .into_iter()
            .find(|s| s.id == input.site.id)
            .ok_or("找不到服务器")?;
        if op == "forget-local" {
            if !checked(&s.id) {
                return Err("服务器本地标识无效".into());
            }
        } else {
            validate(&s)?;
        }
        if op == "hardware-live" {
            if s.revoked || !s.enabled || !l.verified || !l.alive() || l.replies.is_none() {
                return Ok(Value::Null);
            }
            return self.remote_on_shared_link(&mut l, "hardware-status").map(|out| json!(out));
        }
        if s.revoked && !matches!(op, "stop" | "revoke" | "forget-local") {
            return Err("已撤销，请完成云端清理".into());
        }
        match op {
            "xui-info-cache" => return read_cached_panel(&s.id),
            "upgrade" | "refresh" | "refresh-user" | "set_password" | "rdp_install"
            | "browser_package" | "system_package" => {
                let result = self.prepare(Input { site: s, ..input }, op);
                if result.is_ok() && matches!(op, "refresh" | "refresh-user") {
                    l.retry = None;
                }
                return result;
            }
            "rename-alias" => {
                let name = input.custom_alias.trim().to_ascii_lowercase();
                if !checked(&name) {
                    return Err("名称最多 32 个字符，仅支持英文字母、数字、短横线和下划线，并且不能以短横线开头".into());
                }
                // The server renames the pairing folder itself and removes alias
                // folders from older versions, so one directory remains.
                if name != s.alias || !s.custom_alias.is_empty() {
                    let dir = self.dir(&s);
                    let key = dir.join("client");
                    if !key.exists() {
                        restore_key(&dir, &s.id)?;
                    }
                    let _temporary_key = (!l.alive()).then(|| TemporaryKey(key));
                    let out = self
                        .remote_on_link(&s, &mut l, &format!("rename-pairing {name}"))
                        .map_err(|e| {
                            if e.to_string().is_empty() || e.to_string() == "云端操作失败（126）"
                            {
                                "云端管理脚本版本较旧，请先更新管理脚本，再修改回连名称。".into()
                            } else {
                                e
                            }
                        })?;
                    if out != format!("PAIRING_RENAMED {name}") {
                        return Err("云端未确认回连名称".into());
                    }
                    s.alias = name;
                    s.custom_alias.clear();
                    // The live session still runs the manager from the old folder.
                    if l.alive() {
                        l.stop();
                        l.message = "回连名称已修改，正在重新连接".into();
                    }
                }
                self.save(&s)?;
                return Ok(json!(s.login_command()));
            }
            "start" => {
                if !self.standard {
                    return Err("请使用非提权方式启动".into());
                }
                s.enabled = true;
                self.save(&s)?;
                // A manual start may ask for administrator approval again.
                #[cfg(windows)]
                hostbridge::retry();
                l.retry = None;
                l.message = "正在建立反向隧道".into();
            }
            "stop" => {
                self.connection_event(&s, "manual reverse disconnect");
                s.enabled = false;
                self.save(&s)?;
                l.disconnect_cloudcli();
                self.clear(&s, &mut l)?;
                link.verified.store(false, Ordering::Relaxed);
            }
            "revoke" | "forget-local" => {
                let dir = self.dir(&s);
                match fs::symlink_metadata(&dir) {
                    Ok(metadata) => {
                        let expected = self.root.canonicalize()?.join(&s.id);
                        if !metadata.is_dir() || dir.canonicalize()? != expected {
                            return Err("服务器本地配置目录异常，已保留".into());
                        }
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                    Err(error) => return Err(error.into()),
                }
                s.enabled = false;
                s.revoked = true;
                s.public.clear();
                self.save(&s)?;
                l.disconnect_cloudcli();
                self.clear(&s, &mut l)?;
                link.verified.store(false, Ordering::Relaxed);
                link.shared.store(false, Ordering::Relaxed);
                if op == "revoke" {
                    let result = (|| -> Res<()> {
                        restore_key(&dir, &s.id)?;
                        let _temporary_key = TemporaryKey(dir.join("client"));
                        self.remote(&s, "revoke")?;
                        Ok(())
                    })();
                    result.map_err(|e| format!("本机已停用，云端清理未完成。可以重试或仅从本机移除。{e}"))?;
                }
                self.remove_local_site(&s, &dir)?;
            }
            "software-cache" => {
                let cached = self.db()?;
                let mut query =
                    cached.prepare("SELECT report, checked_at FROM software_cache WHERE id=?1")?;
                let mut rows = query.query([&s.id])?;
                return Ok(match rows.next()? {
                    Some(row) => {
                        json!({"report":row.get::<_,String>(0)?,"checkedAt":row.get::<_,i64>(1)?})
                    }
                    None => Value::Null,
                });
            }
            "cloudcli-port" => {
                if input.local_port == Some(0) {
                    return Err("端口号须为 1 到 65535".into());
                }
                s.cloudcli_port = input.local_port;
                self.save(&s)?;
                return Ok(Value::Null);
            }
            "cloudcli-connect" => return self.connect_cloudcli(&mut s, &mut l),
            "cloudcli-disconnect" => {
                self.connection_event(&s, "manual mapping disconnect");
                l.disconnect_cloudcli();
                return Ok(l.cloudcli_status(s.cloudcli_port));
            }
            "manage" | "hardware-status" => {
                let a = if op == "hardware-status" {
                    "hardware-status"
                } else {
                    input.action.as_str()
                };
                let args = a.split_whitespace().collect::<Vec<_>>();
                if !matches!(
                    a,
                    "start"
                        | "stop"
                        | "restart"
                        | "status"
                        | "task-status"
                        | "hardware-status"
                        | "env-check"
                        | "env-repair"
                        | "claude-repair"
                ) && !(args.len() >= 3
                    && args[0] == "job"
                    && matches!(args[1], "install" | "update" | "remove")
                    && args[2..]
                        .iter()
                        .all(|v| matches!(*v, "gh" | "node" | "claude" | "cloudcli")))
                    && !matches!(args.as_slice(), ["job", "select", "node", version] if valid_node_release(version))
                    && args.as_slice() != ["job", "migrate", "cloudcli"]
                    && args.as_slice() != ["job", "expose", "codex"]
                    && args.as_slice() != ["job", "update", "codex"]
                    && args.as_slice() != ["job", "update", "codex", "restart"]
                    && args.as_slice() != ["job", "remove", "codex"]
                {
                    return Err("不支持的操作".into());
                }
                let key = self.dir(&s).join("client");
                if !key.exists() {
                    restore_key(&self.dir(&s), &s.id)?;
                }
                let _temporary_key = (!l.alive()).then(|| TemporaryKey(key));
                let out = self.remote_on_link(&s, &mut l, a)?;
                if a == "hardware-status" {
                    return Ok(json!(out));
                }
                if matches!(a, "status" | "task-status") {
                    cache_panel_domain(&s.id, &out);
                }
                if a == "status" {
                    let report = out
                        .split("\nLOG\n")
                        .next()
                        .unwrap_or("")
                        .lines()
                        .filter(|line| {
                            *line != "BUSY"
                                && !line.starts_with("RDP running ")
                                && *line != "FALKON_RUNNING"
                                && !line.starts_with("FALKON_LOG|")
                                && *line != "BROWSER_RUNNING"
                                && !line.starts_with("BROWSER_LOG|")
                        })
                        .collect::<Vec<_>>()
                        .join("\n");
                    if report.lines().any(|line| line == "SYSTEM_PACKAGES_V1")
                        && !report.lines().any(|line| {
                            line.starts_with("XUI_INSTALLED|") || line == "SYSTEM_RUNNING"
                        })
                    {
                        let _ = clear_cached_panel(&s.id);
                    }
                    let checked_at = std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)?
                        .as_secs();
                    self.db()?.execute(
                        "INSERT INTO software_cache VALUES (?1, ?2, ?3) ON CONFLICT(id) DO UPDATE SET report=excluded.report, checked_at=excluded.checked_at",
                        rusqlite::params![s.id,report,checked_at],
                    )?;
                    return Ok(json!({"report":out,"checkedAt":checked_at}));
                }
                if a == "env-repair" {
                    if let Some(report) = out.strip_prefix("ENV_RESULT_V2\n") {
                        return Ok(json!(report));
                    }
                    let report = self
                        .remote_on_link(&s, &mut l, "env-check")
                        .map_err(|e| format!("{out}，重新验证失败 {e}"))?;
                    return Ok(json!(format!("{out}\n{report}")));
                }
                if a == "stop" {
                    self.connection_event(&s, "service stopped; cancel mapping");
                    l.disconnect_cloudcli();
                }
                return Ok(json!(out));
            }
            _ => return Err("未知请求".into()),
        }
        Ok(Value::Null)
    }
}
#[tauri::command]
async fn office(
    core: tauri::State<'_, Arc<Core>>,
    op: String,
    input: Value,
) -> Result<Value, String> {
    let c = core.inner().clone();
    tauri::async_runtime::spawn_blocking(move || {
        c.dispatch(
            &op,
            serde_json::from_value(input).map_err(|e| e.to_string())?,
        )
        .map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| e.to_string())?
}
#[cfg(windows)]
mod privilege;
fn main() {
    #[cfg(windows)]
    if portable::run_helper() || hostbridge::run_helper() {
        return;
    }
    tauri::Builder::default()
        .plugin(tauri_plugin_autostart::Builder::new().build())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(updates::Available::default())
        .setup(|app| {
            let mut root = app.path().app_local_data_dir()?;
            let legacy = root.with_file_name("com.officebridge.desktop");
            if !root.join("bridge.sqlite").exists() && legacy.join("bridge.sqlite").is_file() {
                root = legacy;
            }
            fs::create_dir_all(&root)?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&root, fs::Permissions::from_mode(0o700))?;
            }
            let instance = fs::OpenOptions::new().create(true).truncate(false)
                .read(true).write(true).open(root.join("instance.lock"))?;
            instance.try_lock().map_err(|_| "stone-bridge 已在运行，请从托盘打开主界面")?;
            app.manage(instance);
            #[cfg(windows)]
            let (user, standard) = (
                std::env::var("USERNAME")?.to_lowercase(),
                privilege::unelevated()?,
            );
            #[cfg(unix)]
            let (user, standard) = {
                let user = run(command("/usr/bin/id").arg("-un")).map_err(|e| e.to_string())?;
                let effective_uid: u32 = run(command("/usr/bin/id").arg("-u"))
                    .map_err(|e| e.to_string())?
                    .parse()?;
                let real_uid: u32 = run(command("/usr/bin/id").arg("-ru"))
                    .map_err(|e| e.to_string())?
                    .parse()?;
                let unelevated = effective_uid != 0
                    && effective_uid == real_uid
                    && std::env::var_os("SUDO_UID").is_none();
                (user, unelevated)
            };
            let mut bin = app.path().resource_dir()?.join("payload");
            if cfg!(debug_assertions) && !bin.exists() {
                bin = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("payload");
            }
            let c = Arc::new(Core {
                root,
                bin,
                user,
                standard,
                links: Default::default(),
            });
            c.init_db().map_err(|e| e.to_string())?;
            for mut site in c.sites().map_err(|e| e.to_string())? {
                if site.enabled {
                    site.enabled = false;
                    c.save(&site).map_err(|e| e.to_string())?;
                }
                if site.alias.is_empty() && !site.revoked {
                    c.reserve_name(&site.id).map_err(|e| e.to_string())?;
                }
            }
            app.manage(c.clone());
            tray::setup(app, c.clone())?;
            thread::spawn(move || while !EXITING.load(Ordering::Relaxed) {
                if c.standard && !updates::stopping_for_update() {
                    for s in c
                        .sites()
                        .unwrap_or_default()
                        .into_iter()
                        .filter(|s| !s.revoked && validate(s).is_ok())
                    {
                        let link = c.link(&s.id);
                        if let Ok(mut l) = link.try_lock() {
                            let now = Instant::now();
                            if !l.connection_work_scheduled
                                && (l.reverse_retry_due(s.enabled, now) || l.cloudcli_check_due(s.enabled, now))
                            {
                                l.connection_work_scheduled = true;
                                let c = c.clone();
                                thread::spawn(move || {
                                    let link = c.link(&s.id);
                                    let mut state = link.lock().unwrap();
                                    if !EXITING.load(Ordering::Relaxed) && !updates::stopping_for_update()
                                    {
                                        if let Some(mut current) = c.sites().unwrap_or_default()
                                            .into_iter().find(|site| site.id == s.id && !site.revoked)
                                        {
                                            c.maintain_connections(&mut current, &mut state);
                                        }
                                    }
                                    state.connection_work_scheduled = false;
                                });
                            }
                        };
                    }
                }
                thread::sleep(Duration::from_secs(2));
            });
            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .invoke_handler(tauri::generate_handler![
            office,
            updates::check_for_update,
            updates::install_update
        ])
        .build(tauri::generate_context!())
        .expect("stone-bridge")
        .run(|app, event| {
            #[cfg(windows)]
            if let tauri::RunEvent::Ready = event {
                portable::app_ready(&app.package_info().version.to_string());
            }
            if let tauri::RunEvent::Exit = event {
                EXITING.store(true, Ordering::Relaxed);
                stop_connections(app);
                // LaunchServices can start the replacement before this process exits.
                #[cfg(target_os = "macos")]
                let _ = app.state::<fs::File>().unlock();
            }
        });
}

fn stop_connections(app: &tauri::AppHandle) {
    let c = app.state::<Arc<Core>>();
    for s in c.sites().unwrap_or_default() {
        if validate(&s).is_ok() {
            let link = c.link(&s.id);
            let mut state = link.lock().unwrap();
            state.disconnect_cloudcli();
            let _ = c.clear(&s, &mut state);
        }
    }
    #[cfg(windows)]
    hostbridge::stop();
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_injection() {
        let mut s = Site {
            id: "new".into(),
            host: "server.example".into(),
            port: 22,
            remote: 2222,
            user: "office".into(),
            admin: "root".into(),
            ..Default::default()
        };
        assert!(validate(&s).is_ok());
        for bad in ["-F", "a b", "a;id", "x\n", "../x", ""] {
            s.host = bad.into();
            assert!(validate(&s).is_err());
        }
    }
    #[test]
    fn key_format() {
        assert!(pubkey("ssh-ed25519 abcd").is_err());
        assert!(!checked("../../"));
        assert!(!checked("-x"));
    }
}

#[cfg(test)]
mod offline;
