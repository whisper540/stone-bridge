//! Windows host bridge, following Safe Code's design
//! (https://github.com/Muchuaner/safe-code, MIT, Copyright (c) 2026 Safe Code contributors).
//!
//! A per-user sshd opens a console window for every remote command. Here an
//! elevated helper installs a SYSTEM scheduled task that runs one sshd per
//! paired server in session 0, so no window reaches the user's desktop. The
//! app refreshes a lease every two seconds; the task stops all sshd 30 seconds
//! after the lease goes stale. Each start asks for administrator approval once,
//! and the reverse tunnel waits for it: there is no per-user sshd fallback.
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    ffi::OsStr,
    fs,
    net::TcpListener,
    os::windows::{ffi::OsStrExt, process::CommandExt},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
    thread,
    time::{Duration, SystemTime},
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, WAIT_OBJECT_0},
    System::Threading::{GetExitCodeProcess, WaitForSingleObject},
    UI::Shell::{ShellExecuteExW, SEE_MASK_NOASYNC, SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW},
};

type Res<T> = Result<T, Box<dyn std::error::Error + Send + Sync>>;

const FLAG: &str = "--host-bridge-install";
const INSTALL: &str = include_str!("hostbridge-install.ps1");
const BROKER: &str = include_str!("hostbridge-broker.ps1");
const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const ERROR_CANCELLED: i32 = 1223;

pub struct SiteKey {
    pub id: String,
    pub host_key: String,
    pub public_key: String,
}

struct Active {
    nonce: String,
    ports: HashMap<String, u16>,
}

#[derive(Default)]
struct State {
    active: Option<Active>,
    // Set when the user declines or the install fails, so automatic retries
    // do not prompt again until the user starts the tunnel by hand.
    declined: Option<String>,
    // True while the UAC prompt and install run in the background.
    installing: bool,
    heartbeat: bool,
}

static STATE: Mutex<Option<State>> = Mutex::new(None);
// Set once the user approves the UAC prompt, while the install still runs.
static APPROVED: AtomicBool = AtomicBool::new(false);
// The heartbeat reads this instead of STATE, which is held while UAC is open.
static LEASE: Mutex<Option<String>> = Mutex::new(None);

// Windows PowerShell 5.1 writes UTF-8 with a BOM, which serde_json rejects.
fn read_text(path: &Path) -> std::io::Result<String> {
    let text = fs::read_to_string(path)?;
    Ok(text.trim_start_matches('\u{feff}').trim().to_owned())
}

fn root() -> PathBuf {
    let data = std::env::var_os("ProgramData").unwrap_or_else(|| r"C:\ProgramData".into());
    PathBuf::from(data).join("StoneBridgeHostBridge")
}

fn request_dir() -> Res<PathBuf> {
    let local = std::env::var_os("LOCALAPPDATA").ok_or("LOCALAPPDATA is not set")?;
    Ok(PathBuf::from(local).join("stone-bridge").join("HostBridge"))
}

fn wide(text: &OsStr) -> Vec<u16> {
    text.encode_wide().chain(Some(0)).collect()
}

fn hidden(program: &str) -> Command {
    let mut command = Command::new(program);
    command.creation_flags(CREATE_NO_WINDOW);
    command
}

fn current_sid() -> Res<String> {
    let system = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    let out = hidden(&format!(r"{system}\System32\whoami.exe"))
        .args(["/user", "/fo", "csv", "/nh"])
        .stdin(Stdio::null())
        .output()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let sid = text
        .trim()
        .rsplit(',')
        .next()
        .unwrap_or("")
        .trim_matches('"')
        .to_owned();
    if !out.status.success() || !sid.starts_with("S-1-") {
        return Err("无法读取当前 Windows 账户".into());
    }
    Ok(sid)
}

fn hex(text: &str, len: usize) -> bool {
    text.len() == len && text.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

// Same rule as main.rs `checked`, so the id is a plain folder name.
fn valid_site_id(id: &str) -> bool {
    (1..=32).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-')
        && !id.starts_with('-')
}

fn valid_username(name: &str) -> bool {
    (1..=128).contains(&name.len())
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'@' | b'-'))
}

fn valid_public_key(key: &str) -> bool {
    let mut parts = key.split(' ');
    parts.next() == Some("ssh-ed25519")
        && parts.next().is_some_and(|data| {
            data.len() == 68
                && data
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'='))
        })
        && parts.next().is_none()
}

fn valid_host_key(key: &str) -> bool {
    let key = key.trim();
    key.len() < 8192
        && key.starts_with("-----BEGIN OPENSSH PRIVATE KEY-----")
        && key.ends_with("-----END OPENSSH PRIVATE KEY-----")
        && key
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"+/=- \r\n".contains(&b))
}

// Checks every field the elevated helper passes on to the SYSTEM installer.
fn validate_request(request: &Value, file_nonce: &str, sid: &str, user: &str) -> Res<Value> {
    let text = |name: &str| request[name].as_str().unwrap_or("");
    if text("Nonce") != file_nonce || !hex(file_nonce, 32) {
        return Err("本机控制请求编号无效".into());
    }
    if text("Sid") != sid {
        return Err("请用当前 Windows 账户本人授权，不能使用其他管理员账户".into());
    }
    let name = text("Username");
    if !valid_username(name) || !name.eq_ignore_ascii_case(user) {
        return Err("当前 Windows 账户名暂不支持本机控制".into());
    }
    let sites = request["Sites"].as_array().ok_or("缺少服务器列表")?;
    if sites.is_empty() || sites.len() > 32 {
        return Err("服务器数量无效".into());
    }
    let mut ids = Vec::new();
    let mut ports = Vec::new();
    let mut clean = Vec::new();
    for site in sites {
        let id = site["Id"].as_str().unwrap_or("");
        let port = site["Port"].as_u64().unwrap_or(0);
        let host = site["HostKey"].as_str().unwrap_or("");
        let public = site["PublicKey"].as_str().unwrap_or("");
        if !valid_site_id(id) || ids.contains(&id) {
            return Err("服务器编号无效".into());
        }
        if !(49152..=65535).contains(&port) || ports.contains(&port) {
            return Err("本机 SSH 端口无效".into());
        }
        if !valid_host_key(host) || !valid_public_key(public) {
            return Err("SSH 密钥格式无效".into());
        }
        ids.push(id);
        ports.push(port);
        clean.push(json!({"Id": id, "Port": port, "HostKey": host, "PublicKey": public}));
    }
    Ok(json!({"Nonce": file_nonce, "Sid": sid, "Username": name, "Sites": clean}))
}

/// Runs the elevated install when started as `stone-bridge.exe --host-bridge-install <request>`.
pub fn run_helper() -> bool {
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    if args.len() != 2 || args[0] != FLAG {
        return false;
    }
    let path = PathBuf::from(&args[1]);
    let code = match elevated_install(&path) {
        Ok(()) => 0,
        Err(error) => {
            let _ = fs::write(path.with_extension("error"), error.to_string());
            1
        }
    };
    std::process::exit(code);
}

fn elevated_install(path: &Path) -> Res<()> {
    let dir = request_dir()?.canonicalize()?;
    let path = path.canonicalize()?;
    let name = path.file_name().and_then(OsStr::to_str).unwrap_or("");
    let nonce = name
        .strip_prefix("request-")
        .and_then(|rest| rest.strip_suffix(".json"))
        .unwrap_or("");
    if path.parent() != Some(dir.as_path()) || !hex(nonce, 32) || fs::metadata(&path)?.len() > 65536 {
        return Err("本机控制安装请求无效".into());
    }
    let request: Value = serde_json::from_str(&fs::read_to_string(&path)?)?;
    let user = std::env::var("USERNAME")?;
    let mut clean = validate_request(&request, nonce, &current_sid()?, &user)?;
    let payload = std::env::current_exe()?
        .parent()
        .ok_or("找不到程序目录")?
        .join("payload");
    if !payload.join("sshd.exe").is_file() {
        return Err("程序目录缺少 OpenSSH 组件".into());
    }
    clean["Payload"] = json!(payload.to_string_lossy());
    let script: Vec<u8> = INSTALL
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect();
    use base64::Engine;
    let encoded = base64::engine::general_purpose::STANDARD.encode(script);
    let system = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    let out = hidden(&format!(r"{system}\System32\WindowsPowerShell\v1.0\powershell.exe"))
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand"])
        .arg(encoded)
        .env("SB_HOSTBRIDGE", clean.to_string())
        .env("SB_HOSTBRIDGE_BROKER", BROKER)
        .stdin(Stdio::null())
        .output()?;
    if !out.status.success() {
        let error = String::from_utf8_lossy(&out.stderr);
        let line = error.lines().find(|l| !l.trim().is_empty()).unwrap_or("未知错误");
        return Err(format!("本机 SSH 安装失败：{}", line.trim()).into());
    }
    Ok(())
}

// Runs stone-bridge.exe elevated and waits for it. Returns Ok(false) when the
// user cancels the UAC prompt.
fn run_elevated(request: &Path) -> Res<bool> {
    let exe = std::env::current_exe()?;
    let verb = wide(OsStr::new("runas"));
    let file = wide(exe.as_os_str());
    let params = wide(OsStr::new(&format!("{FLAG} \"{}\"", request.display())));
    let directory = wide(exe.parent().ok_or("找不到程序目录")?.as_os_str());
    let mut info: SHELLEXECUTEINFOW = unsafe { std::mem::zeroed() };
    info.cbSize = std::mem::size_of::<SHELLEXECUTEINFOW>() as u32;
    info.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    info.lpVerb = verb.as_ptr();
    info.lpFile = file.as_ptr();
    info.lpParameters = params.as_ptr();
    info.lpDirectory = directory.as_ptr();
    info.nShow = 0;
    // SAFETY: every string is NUL-terminated and outlives the call.
    if unsafe { ShellExecuteExW(&mut info) } == 0 {
        let error = std::io::Error::last_os_error();
        if error.raw_os_error() == Some(ERROR_CANCELLED) {
            return Ok(false);
        }
        return Err(error.into());
    }
    if info.hProcess.is_null() {
        return Err("未能启动管理员授权".into());
    }
    APPROVED.store(true, Ordering::Relaxed);
    let mut code = 1;
    // SAFETY: hProcess is ours because of SEE_MASK_NOCLOSEPROCESS.
    unsafe {
        let waited = WaitForSingleObject(info.hProcess, 10 * 60 * 1000);
        if waited == WAIT_OBJECT_0 {
            GetExitCodeProcess(info.hProcess, &mut code);
        }
        CloseHandle(info.hProcess);
    }
    if code != 0 {
        let error = fs::read_to_string(request.with_extension("error"))
            .unwrap_or_else(|_| "本机 SSH 未完成部署".into());
        return Err(error.into());
    }
    Ok(true)
}

fn free_port(taken: &HashMap<String, u16>) -> Res<u16> {
    for _ in 0..50 {
        let port = TcpListener::bind("127.0.0.1:0")?.local_addr()?.port();
        if port >= 49152 && !taken.values().any(|&p| p == port) {
            return Ok(port);
        }
    }
    Err("未找到空闲的本机 SSH 端口".into())
}

fn install(sites: &[SiteKey], ports: &HashMap<String, u16>) -> Res<String> {
    let nonce = uuid::Uuid::new_v4().simple().to_string();
    let dir = request_dir()?;
    fs::create_dir_all(&dir)?;
    let request = dir.join(format!("request-{nonce}.json"));
    let body = json!({
        "Nonce": nonce,
        "Sid": current_sid()?,
        "Username": std::env::var("USERNAME")?,
        "Sites": sites.iter().map(|s| json!({
            "Id": s.id, "Port": ports[&s.id], "HostKey": s.host_key, "PublicKey": s.public_key,
        })).collect::<Vec<_>>(),
    });
    fs::write(&request, body.to_string())?;
    let result = run_elevated(&request);
    let _ = fs::remove_file(&request);
    let _ = fs::remove_file(request.with_extension("error"));
    if !result? {
        return Err("未获得管理员授权".into());
    }
    let ready: Value = serde_json::from_str(&read_text(&root().join("result.json"))?)?;
    if ready["Nonce"].as_str() != Some(nonce.as_str()) || ready["Ready"].as_bool() != Some(true) {
        return Err("本机 SSH 安装结果不匹配".into());
    }
    Ok(nonce)
}

fn heartbeat() {
    let lease = root().join("lease");
    loop {
        thread::sleep(Duration::from_secs(2));
        let Some(nonce) = LEASE.lock().unwrap().clone() else {
            continue;
        };
        if read_text(&lease).is_ok_and(|t| t == nonce) {
            if let Ok(file) = fs::OpenOptions::new().write(true).open(&lease) {
                let _ = file.set_modified(SystemTime::now());
            }
        }
    }
}

/// True while the SYSTEM broker for `nonce` is running.
pub fn running(nonce: &str) -> bool {
    let root = root();
    if read_text(&root.join("stopped.txt")).is_ok_and(|t| t == nonce) {
        return false;
    }
    let alive = root.join("alive.txt");
    read_text(&alive).is_ok_and(|t| t == nonce)
        && fs::metadata(&alive)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.elapsed().ok())
            .is_some_and(|age| age < Duration::from_secs(10))
}

/// Returns the session-0 sshd port for `site` and its broker nonce. When the
/// bridge is not ready it starts the install (one UAC prompt) in the background
/// and returns the reason at once, so the caller retries later instead of
/// blocking while the prompt is open.
pub fn port(sites: Vec<SiteKey>, site: &str) -> Result<(u16, String), String> {
    let mut guard = STATE.lock().unwrap();
    let state = guard.get_or_insert_with(State::default);
    let mut ports = HashMap::new();
    if let Some(active) = &state.active {
        if running(&active.nonce) {
            if let Some(&port) = active.ports.get(site) {
                return Ok((port, active.nonce.clone()));
            }
            ports = active.ports.clone();
        }
    }
    if let Some(reason) = &state.declined {
        return Err(format!("{reason}。点“断开”后再点“建立反向隧道”可重新授权"));
    }
    const WAITING: &str = "等待管理员授权，请在 UAC 窗口中点“是”";
    if state.installing {
        return Err(if APPROVED.load(Ordering::Relaxed) {
            "已授权，正在部署后台 SSH…".into()
        } else {
            WAITING.into()
        });
    }
    ports.retain(|id, _| sites.iter().any(|s| &s.id == id));
    for s in &sites {
        if !ports.contains_key(&s.id) {
            let port = free_port(&ports).map_err(|e| e.to_string())?;
            ports.insert(s.id.clone(), port);
        }
    }
    state.installing = true;
    APPROVED.store(false, Ordering::Relaxed);
    thread::spawn(move || {
        let result = install(&sites, &ports);
        let mut guard = STATE.lock().unwrap();
        let state = guard.get_or_insert_with(State::default);
        state.installing = false;
        match result {
            Ok(nonce) => {
                *LEASE.lock().unwrap() = Some(nonce.clone());
                if !state.heartbeat {
                    state.heartbeat = true;
                    thread::spawn(heartbeat);
                }
                state.active = Some(Active { nonce, ports });
            }
            Err(error) => state.declined = Some(error.to_string()),
        }
    });
    Err(WAITING.into())
}

/// True while the UAC prompt or the install it started is still running.
pub fn installing() -> bool {
    STATE.lock().unwrap().as_ref().is_some_and(|state| state.installing)
}

/// Lets the next connection ask for administrator approval again.
pub fn retry() {
    if let Some(state) = STATE.lock().unwrap().as_mut() {
        state.declined = None;
    }
}

/// Ends the lease so the SYSTEM task stops its sshd within a second.
pub fn stop() {
    if let Some(nonce) = LEASE.lock().unwrap().take() {
        let lease = root().join("lease");
        if read_text(&lease).is_ok_and(|t| t == nonce) {
            let _ = fs::remove_file(lease);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOST: &str = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmU=\n-----END OPENSSH PRIVATE KEY-----\n";
    const PUBLIC: &str = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGk2Ztb0yLzP6r1yFqYbZ8nVt7wq3o0ZlCw0Xb2l9TQx";

    fn request(sites: Value) -> Value {
        json!({"Nonce": "0123456789abcdef0123456789abcdef", "Sid": "S-1-5-21-1", "Username": "stone", "Sites": sites})
    }

    #[test]
    fn reads_powershell_utf8_with_bom() {
        let path = std::env::temp_dir().join(format!("sb-bom-{}.json", std::process::id()));
        fs::write(&path, "\u{feff}{\"Ready\": true}\r\n").unwrap();
        let value: Value = serde_json::from_str(&read_text(&path).unwrap()).unwrap();
        let _ = fs::remove_file(&path);
        assert_eq!(value["Ready"], true);
    }

    #[test]
    fn accepts_a_valid_request() {
        let r = request(json!([{"Id": "sb-0123456789abcdef", "Port": 50000, "HostKey": HOST, "PublicKey": PUBLIC}]));
        let clean = validate_request(&r, "0123456789abcdef0123456789abcdef", "S-1-5-21-1", "Stone").unwrap();
        assert_eq!(clean["Sites"][0]["Port"], 50000);
    }

    #[test]
    fn rejects_tampered_requests() {
        let site = |id: &str, port: u64, key: &str| json!({"Id": id, "Port": port, "HostKey": HOST, "PublicKey": key});
        let nonce = "0123456789abcdef0123456789abcdef";
        for (r, sid) in [
            (request(json!([site("sb-1", 50000, PUBLIC)])), "S-1-5-21-2"),
            (request(json!([site("sb-1;x", 50000, PUBLIC)])), "S-1-5-21-1"),
            (request(json!([site("..", 50000, PUBLIC)])), "S-1-5-21-1"),
            (request(json!([site("sb-1", 80, PUBLIC)])), "S-1-5-21-1"),
            (request(json!([site("sb-1", 50000, "ssh-rsa AAAA")])), "S-1-5-21-1"),
            (request(json!([site("sb-1", 50000, PUBLIC), site("sb-2", 50000, PUBLIC)])), "S-1-5-21-1"),
            (request(json!([])), "S-1-5-21-1"),
        ] {
            assert!(validate_request(&r, nonce, sid, "stone").is_err());
        }
        let r = request(json!([site("sb-1", 50000, PUBLIC)]));
        assert!(validate_request(&r, "ffffffffffffffffffffffffffffffff", "S-1-5-21-1", "stone").is_err());
        assert!(validate_request(&r, nonce, "S-1-5-21-1", "other").is_err());
    }
}
