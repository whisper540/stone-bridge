//! Runs the bundled sshd on a desktop that is never shown.
//!
//! Win32-OpenSSH starts every session detached from any console, so each
//! command a remote AI runs (cmd.exe and the console tools it calls) opens a
//! new console window. Windows creates those windows on the desktop of the
//! process tree, so placing sshd on a hidden desktop keeps them off screen.
use std::{
    ffi::OsStr,
    fs::{File, OpenOptions},
    io,
    os::windows::{ffi::OsStrExt, io::AsRawHandle},
    path::Path,
    ptr,
};
use windows_sys::Win32::{
    Foundation::{
        CloseHandle, SetHandleInformation, GENERIC_ALL, HANDLE, HANDLE_FLAG_INHERIT, WAIT_TIMEOUT,
    },
    System::{
        StationsAndDesktops::{CloseDesktop, CreateDesktopW, HDESK},
        Threading::{
            CreateProcessW, TerminateProcess, WaitForSingleObject, CREATE_NO_WINDOW,
            PROCESS_INFORMATION, STARTF_USESTDHANDLES, STARTUPINFOW,
        },
    },
};

const DESKTOP: &str = "StoneBridgeHidden";

fn wide(text: &OsStr) -> Vec<u16> {
    text.encode_wide().chain(Some(0)).collect()
}

// Win32-OpenSSH breaks its POSIX argv[0] handling when given a `\\?\` verbatim path.
fn plain_program_path(program: &Path) -> Vec<u16> {
    let units: Vec<u16> = program.as_os_str().encode_wide().collect();
    const VERBATIM: [u16; 4] = [b'\\' as u16, b'\\' as u16, b'?' as u16, b'\\' as u16];
    const UNC: [u16; 4] = [b'U' as u16, b'N' as u16, b'C' as u16, b'\\' as u16];
    if units.starts_with(&VERBATIM) {
        if units.len() >= 8
            && units[4..8]
                .iter()
                .zip(UNC)
                .all(|(&a, b)| (if (b'a' as u16..=b'z' as u16).contains(&a) { a - 32 } else { a }) == b)
        {
            let mut normalized = Vec::with_capacity(units.len() - 6);
            normalized.extend_from_slice(&[b'\\' as u16, b'\\' as u16]);
            normalized.extend_from_slice(&units[8..]);
            return normalized;
        }
        return units[4..].to_vec();
    }
    units
}

// Quote one argument the way CommandLineToArgvW and the MSVC runtime split it.
fn quote(arg: &OsStr, line: &mut Vec<u16>) {
    const QUOTE: u16 = b'"' as u16;
    const BACKSLASH: u16 = b'\\' as u16;
    let units: Vec<u16> = arg.encode_wide().collect();
    if !units.is_empty()
        && !units
            .iter()
            .any(|&unit| unit == b' ' as u16 || unit == b'\t' as u16 || unit == QUOTE)
    {
        line.extend_from_slice(&units);
        return;
    }
    line.push(QUOTE);
    let mut backslashes = 0;
    for &unit in &units {
        if unit == BACKSLASH {
            backslashes += 1;
            continue;
        }
        let escaped = if unit == QUOTE { backslashes * 2 + 1 } else { backslashes };
        line.extend(std::iter::repeat_n(BACKSLASH, escaped));
        backslashes = 0;
        line.push(unit);
    }
    line.extend(std::iter::repeat_n(BACKSLASH, backslashes * 2));
    line.push(QUOTE);
}

fn inheritable(file: &File) -> io::Result<HANDLE> {
    let handle = file.as_raw_handle() as HANDLE;
    // SAFETY: the handle belongs to `file`, which outlives the CreateProcessW call.
    if unsafe { SetHandleInformation(handle, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(handle)
}

pub struct HiddenProcess {
    process: HANDLE,
    desktop: HDESK,
}

// SAFETY: both handles are owned by this value and are not shared. Windows
// process and desktop handles may be used and closed from any thread.
unsafe impl Send for HiddenProcess {}

impl HiddenProcess {
    pub fn spawn(program: &Path, args: &[&OsStr], log: File) -> io::Result<Self> {
        let mut name = wide(OsStr::new(DESKTOP));
        // SAFETY: `name` is NUL-terminated. Returns the existing desktop if an
        // earlier tunnel created it.
        let desktop = unsafe {
            CreateDesktopW(
                name.as_ptr(),
                ptr::null(),
                ptr::null(),
                0,
                GENERIC_ALL,
                ptr::null(),
            )
        };
        if desktop.is_null() {
            return Err(io::Error::last_os_error());
        }
        let spawned = (|| {
            let input = File::open("NUL")?;
            let output = OpenOptions::new().write(true).open("NUL")?;
            let mut info: STARTUPINFOW = unsafe { std::mem::zeroed() };
            info.cb = std::mem::size_of::<STARTUPINFOW>() as u32;
            info.lpDesktop = name.as_mut_ptr();
            info.dwFlags = STARTF_USESTDHANDLES;
            info.hStdInput = inheritable(&input)?;
            info.hStdOutput = inheritable(&output)?;
            info.hStdError = inheritable(&log)?;
            let plain = plain_program_path(program);
            let mut application = plain.clone();
            application.push(0);
            let plain_os: std::ffi::OsString = std::os::windows::ffi::OsStringExt::from_wide(&plain);
            let mut line = Vec::new();
            quote(&plain_os, &mut line);
            for arg in args {
                line.push(b' ' as u16);
                quote(arg, &mut line);
            }
            line.push(0);
            let mut process: PROCESS_INFORMATION = unsafe { std::mem::zeroed() };
            // SAFETY: every pointer refers to a live, NUL-terminated buffer or
            // a struct on this stack frame for the duration of the call.
            let ok = unsafe {
                CreateProcessW(
                    application.as_ptr(),
                    line.as_mut_ptr(),
                    ptr::null(),
                    ptr::null(),
                    1,
                    CREATE_NO_WINDOW,
                    ptr::null(),
                    ptr::null(),
                    &info,
                    &mut process,
                )
            };
            if ok == 0 {
                return Err(io::Error::last_os_error());
            }
            // SAFETY: the primary thread handle is ours and not needed.
            unsafe { CloseHandle(process.hThread) };
            Ok(process.hProcess)
        })();
        match spawned {
            Ok(process) => Ok(Self { process, desktop }),
            Err(error) => {
                // SAFETY: close the desktop handle opened above exactly once.
                unsafe { CloseDesktop(desktop) };
                Err(error)
            }
        }
    }

    pub fn running(&mut self) -> bool {
        // SAFETY: the process handle stays open until drop.
        unsafe { WaitForSingleObject(self.process, 0) == WAIT_TIMEOUT }
    }
}

impl Drop for HiddenProcess {
    fn drop(&mut self) {
        // SAFETY: both handles are owned by this value and closed exactly once.
        unsafe {
            TerminateProcess(self.process, 1);
            WaitForSingleObject(self.process, 5000);
            CloseHandle(self.process);
            CloseDesktop(self.desktop);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{plain_program_path, quote};
    use std::{ffi::OsStr, path::Path};

    fn quoted(arg: &str) -> String {
        let mut line = Vec::new();
        quote(OsStr::new(arg), &mut line);
        String::from_utf16(&line).unwrap()
    }

    fn plain(path: &str) -> String {
        String::from_utf16(&plain_program_path(Path::new(path))).unwrap()
    }

    #[test]
    fn quotes_windows_arguments() {
        assert_eq!(quoted("-D"), "-D");
        assert_eq!(quoted(r"C:\Users\a b\sshd_config"), r#""C:\Users\a b\sshd_config""#);
        assert_eq!(quoted(r"C:\a b\"), r#""C:\a b\\""#);
        assert_eq!(quoted(r#"a"b"#), r#""a\"b""#);
        assert_eq!(quoted(""), r#""""#);
    }

    #[test]
    fn strips_verbatim_prefix_from_program_path() {
        assert_eq!(
            plain(r"\\?\C:\Users\stone\payload\sshd.exe"),
            r"C:\Users\stone\payload\sshd.exe"
        );
        assert_eq!(
            plain(r"\\?\UNC\server\share\payload\sshd.exe"),
            r"\\server\share\payload\sshd.exe"
        );
        assert_eq!(
            plain(r"C:\Users\stone\payload\sshd.exe"),
            r"C:\Users\stone\payload\sshd.exe"
        );
    }
}
