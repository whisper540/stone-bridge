use std::{
    fs::{self, File},
    io::{self, Cursor},
    path::{Path, PathBuf},
    process::{self, Command},
    thread,
    time::{Duration, Instant},
};
use windows_sys::Win32::{
    Foundation::{CloseHandle, HANDLE, WAIT_OBJECT_0},
    System::Threading::{OpenProcess, WaitForSingleObject, PROCESS_SYNCHRONIZE},
};

pub const TARGET: &str = "windows-x86_64-portable";
const EXE: &str = "stone-bridge.exe";
const MARKER: &str = "portable.marker";
const PACK_FOLDER: &str = "stone-bridge-Win64";
const WORK: &str = ".stone-bridge-update";
const ERROR: &str = ".stone-bridge-update-error.txt";
const PARTS: [&str; 2] = [EXE, "payload"];

fn root() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let root = exe.parent()?;
    (exe.file_name()? == EXE
        && root.join(MARKER).is_file()
        && !root.join("uninstall.exe").is_file())
    .then(|| root.to_path_buf())
}

pub fn enabled() -> bool {
    root().is_some()
}

pub fn last_error() -> Option<String> {
    fs::read_to_string(root()?.join(ERROR)).ok()
}

fn error(message: &str) -> io::Error {
    io::Error::other(message)
}

fn pause_until(timeout: Duration, mut done: impl FnMut() -> bool) -> bool {
    let end = Instant::now() + timeout;
    while !done() {
        if Instant::now() >= end {
            return false;
        }
        thread::sleep(Duration::from_millis(100));
    }
    true
}

// Used only after Tauri has verified the complete ZIP and the signed release version.
fn unpack(bytes: &[u8], dest: &Path) -> super::Res<()> {
    let mut archive = zip::ZipArchive::new(Cursor::new(bytes))?;
    for index in 0..archive.len() {
        let mut entry = archive.by_index(index)?;
        let path = entry.enclosed_name().ok_or("便携包路径无效")?;
        let path = path.strip_prefix(PACK_FOLDER)?;
        if path.as_os_str().is_empty() && entry.is_dir() {
            continue;
        }
        if path != Path::new(EXE) && path != Path::new(MARKER) && !path.starts_with("payload") {
            return Err("便携包包含未知文件".into());
        }
        if entry.is_symlink() || path.to_string_lossy().contains(':') {
            return Err("便携包包含不支持的路径".into());
        }
        let target = dest.join(path);
        if entry.is_dir() {
            fs::create_dir_all(target)?;
        } else {
            fs::create_dir_all(target.parent().unwrap())?;
            let mut file = File::create_new(target)?;
            io::copy(&mut entry, &mut file)?;
        }
    }
    for file in [
        EXE,
        MARKER,
        "payload/ssh.exe",
        "payload/sshd.exe",
        "payload/ssh-keygen.exe",
        "payload/sftp-server.exe",
    ] {
        if !dest.join(file).is_file() {
            return Err(format!("便携包缺少 {file}").into());
        }
    }
    Ok(())
}

pub fn prepare(bytes: &[u8], version: &str) -> super::Res<()> {
    let root = root().ok_or("当前程序不是免安装版")?;
    let work = root.join(WORK);
    fs::create_dir(&work)?;
    let result = (|| -> super::Res<()> {
        unpack(bytes, &work.join("new"))?;
        fs::create_dir(work.join("old"))?;
        let helper = work.join("helper.exe");
        fs::copy(root.join(EXE), &helper)?;
        let mut child = Command::new(&helper)
            .arg("--portable-apply")
            .arg(process::id().to_string())
            .arg(version)
            .spawn()?;
        if !pause_until(Duration::from_secs(5), || work.join("ready").is_file()) {
            let _ = child.kill();
            let _ = child.wait();
            return Err("更新程序未能启动".into());
        }
        let _ = fs::remove_file(root.join(ERROR));
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&work);
    }
    result
}

fn wait_for_process(pid: u32, timeout: u32) -> io::Result<()> {
    // SAFETY: wait on the owned process handle and release it after the wait.
    let handle: HANDLE = unsafe { OpenProcess(PROCESS_SYNCHRONIZE, 0, pid) };
    if handle.is_null() {
        return Err(io::Error::last_os_error());
    }
    let result = unsafe { WaitForSingleObject(handle, timeout) };
    unsafe { CloseHandle(handle) };
    if result == WAIT_OBJECT_0 {
        Ok(())
    } else {
        Err(error("等待应用退出超时"))
    }
}

fn replace(source: &Path, dest: &Path) -> io::Result<()> {
    let mut result = Ok(());
    pause_until(Duration::from_secs(2), || {
        result = fs::rename(source, dest);
        result.is_ok()
    });
    result
}

fn restore(root: &Path, work: &Path) -> io::Result<()> {
    let mut failure = None;
    for part in PARTS.into_iter().rev() {
        let backup = work.join("old").join(part);
        if backup.exists() {
            let live = root.join(part);
            let restored = if live.exists() {
                replace(&live, &work.join("new").join(part)).and_then(|()| replace(&backup, &live))
            } else {
                replace(&backup, &live)
            };
            if let Err(err) = restored {
                failure.get_or_insert(err);
            }
        }
    }
    failure.map_or(Ok(()), Err)
}

fn apply(root: &Path, work: &Path, version: &str) -> io::Result<()> {
    for part in PARTS {
        let live = root.join(part);
        replace(&live, &work.join("old").join(part))?;
        replace(&work.join("new").join(part), &live)?;
    }
    let mut app = Command::new(root.join(EXE))
        .current_dir(root)
        .arg("--portable-ready")
        .arg(process::id().to_string())
        .arg(version)
        .spawn()?;
    let healthy = work.join("healthy");
    pause_until(Duration::from_secs(35), || {
        healthy.is_file() || app.try_wait().is_ok_and(|status| status.is_some())
    });
    if healthy.is_file() && app.try_wait()?.is_none() {
        return Ok(());
    }
    let _ = app.kill();
    let _ = app.wait();
    Err(error("新版未能正常启动"))
}

pub fn run_helper() -> bool {
    let mut args = std::env::args().skip(1);
    if args.next().as_deref() != Some("--portable-apply") {
        return false;
    }
    let mut run = || -> io::Result<()> {
        let pid: u32 = args
            .next()
            .and_then(|arg| arg.parse().ok())
            .ok_or(error("进程无效"))?;
        let version = args.next().ok_or(error("缺少版本"))?;
        let exe = std::env::current_exe()?;
        let work = exe.parent().ok_or(error("更新目录无效"))?;
        let root = work.parent().ok_or(error("应用目录无效"))?;
        if exe.file_name().and_then(|name| name.to_str()) != Some("helper.exe")
            || work.file_name().and_then(|name| name.to_str()) != Some(WORK)
            || !root.join(MARKER).is_file()
            || !root.join(EXE).is_file()
            || !work.join("old").is_dir()
        {
            return Err(error("更新目录无效"));
        }
        // Open the old app's handle before signaling that it can exit.
        let handle = unsafe { OpenProcess(PROCESS_SYNCHRONIZE, 0, pid) };
        if handle.is_null() {
            return Err(io::Error::last_os_error());
        }
        let ready = fs::write(work.join("ready"), []);
        let exited = if ready.is_ok() {
            (unsafe { WaitForSingleObject(handle, 120_000) }) == WAIT_OBJECT_0
        } else {
            false
        };
        unsafe { CloseHandle(handle) };
        ready?;
        if !exited {
            let _ = fs::write(root.join(ERROR), "旧版未能退出，升级取消。");
            let _ = fs::write(work.join("finished"), []);
            return Ok(());
        }
        if let Err(update_error) = apply(root, work, &version) {
            if let Err(restore_error) = restore(root, work) {
                let message = format!("升级失败，自动回退遇到错误。旧版备份在 {}：{restore_error}。原错误：{update_error}",
                                      work.join("old").display());
                fs::write(root.join(ERROR), message)?;
                return Ok(());
            }
            let _ = fs::write(
                root.join(ERROR),
                format!("免安装版升级失败，已恢复旧版。{update_error}"),
            );
            let _ = fs::write(work.join("finished"), []);
            Command::new(root.join(EXE))
                .current_dir(root)
                .arg("--portable-finish")
                .arg(process::id().to_string())
                .spawn()?;
        } else {
            fs::write(work.join("finished"), [])?;
        }
        Ok(())
    };
    let _ = run();
    true
}

pub fn app_ready(version: &str) {
    let Some(root) = root() else { return };
    let work = root.join(WORK);
    let mut args = std::env::args().skip(1);
    let mode = args.next();
    let pid: Option<u32> = args.next().and_then(|arg| arg.parse().ok());
    match (mode.as_deref(), pid) {
        (Some("--portable-ready"), Some(pid)) if args.next().as_deref() == Some(version) => {
            if fs::write(work.join("healthy"), []).is_ok() {
                clean_when_finished(work, pid);
            }
        }
        (Some("--portable-finish"), Some(pid)) => clean_when_finished(work, pid),
        _ if work.join("finished").is_file() => {
            let _ = fs::remove_dir_all(work);
        }
        _ => {}
    }
}

fn clean_when_finished(work: PathBuf, pid: u32) {
    thread::spawn(move || {
        let _ = wait_for_process(pid, 10_000);
        if work.join("finished").is_file() {
            let _ = fs::remove_dir_all(work);
        }
    });
}
