use windows_sys::Win32::{
    Foundation::CloseHandle,
    Security::TOKEN_QUERY,
    Security::{GetTokenInformation, TokenElevation, TOKEN_ELEVATION},
    System::Threading::{GetCurrentProcess, OpenProcessToken},
};

// Group membership also includes deny-only SIDs on a filtered Windows token.
pub fn unelevated() -> std::io::Result<bool> {
    let mut elevation = TOKEN_ELEVATION::default();
    let mut written = 0;
    let size = std::mem::size_of::<TOKEN_ELEVATION>() as u32;
    let mut token = std::ptr::null_mut();
    // SAFETY: use the current process handle and a valid output pointer.
    if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) } == 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: the query handle belongs to this process. Both output buffers
    // remain live for this synchronous call.
    let ok = unsafe {
        GetTokenInformation(
            token,
            TokenElevation,
            std::ptr::addr_of_mut!(elevation).cast(),
            size,
            &mut written,
        )
    };
    let error = std::io::Error::last_os_error();
    // SAFETY: close our owned token handle exactly once.
    unsafe {
        CloseHandle(token);
    }
    if ok == 0 {
        return Err(error);
    }
    if written != size {
        return Err(std::io::Error::other("无法确认当前权限"));
    }
    Ok(elevation.TokenIsElevated == 0)
}
#[test]
fn process_token_is_readable() {
    println!("unelevated = {}", unelevated().unwrap());
}
