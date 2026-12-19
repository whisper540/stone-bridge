use super::*;
use std::io::{BufRead, BufReader};

pub fn validate_change(mode: &str, create: bool, value: &str) -> Res<()> {
    let mandatory = mode == "set_password";
    if value.is_empty() && !mandatory {
        return Ok(());
    }
    if !mandatory && !(mode == "prepare" && create) {
        return Err("复用账号不会修改密码，请进入管理页操作".into());
    }
    if value.trim().is_empty() || value.contains(['\r', '\n', '\0']) || value.len() > 511 {
        return Err("新密码不能为空白、包含换行或超过 511 字节".into());
    }
    Ok(())
}

fn request(s: &Site, using_key: bool) -> Res<String> {
    validate(s)?;
    let (brand, id) = if s.id.starts_with("ob-") {
        ("office-bridge", &s.id)
    } else {
        ("stone-bridge", &s.alias)
    };
    if !checked(id) || s.revoked {
        return Err("请核对当前配对".into());
    }
    let sudo = if s.admin == "root" {
        ""
    } else if using_key {
        "sudo -n "
    } else {
        "sudo -S -p 'SB_AUTH\n' "
    };
    Ok(format!(
        "{sudo}/bin/bash -c {} bridge {} {brand} {id} {}",
        shell(&include_str!("account.sh").replace('\r', "")),
        s.user,
        shell(&pubkey(&s.public)?)
    ))
}

// Wait for the server to ask for each input. A cached or passwordless sudo
// session skips SB_AUTH; an administrator secret can never become chpasswd input.
fn wait_ready(reader: &mut impl BufRead, writer: &mut impl Write, auth: Option<&str>) -> Res<()> {
    let mut auth = auth;
    for _ in 0..64 {
        let mut line = Vec::new();
        if reader.take(4096).read_until(b'\n', &mut line)? == 0 {
            break;
        }
        match line.as_slice() {
            b"SB_AUTH\n" => {
                let pw = auth.take().ok_or("管理员验证失败")?;
                if pw.contains(['\n', '\r', '\0']) {
                    return Err("管理员密码格式不支持".into());
                }
                writeln!(writer, "{pw}")?;
                writer.flush()?;
            }
            b"SB_READY\n" => return Ok(()),
            b"SB_DENIED\n" => {
                return Err(
                    "目标不是可管理的本地普通账号、配对公钥不匹配，或服务器不支持改密".into(),
                )
            }
            _ => {}
        }
    }
    Err("管理员权限验证失败，未发送普通用户密码。请检查 sudo 权限".into())
}
pub fn set(
    session: &ssh2::Session,
    s: &Site,
    identity: &str,
    admin: &str,
    password: &str,
) -> Res<()> {
    validate_change("set_password", false, password)?;
    let cmd = request(s, !identity.is_empty())?;
    let mut ch = session.channel_session()?;
    ch.handle_extended_data(ssh2::ExtendedData::Merge)?;
    ch.exec(&cmd)?;
    let mut reader = BufReader::new(ch.clone());
    let auth = (s.admin != "root" && identity.is_empty()).then_some(admin);
    wait_ready(&mut reader, &mut ch, auth)?;
    let unknown = "连接异常，无法确认密码是否更改，请核实后再操作";
    writeln!(ch, "{password}").map_err(|_| unknown)?;
    ch.send_eof().map_err(|_| unknown)?;
    let mut confirmed = false;
    for line in reader.split(b'\n') {
        if line.map_err(|_| unknown)? == b"SB_CHANGED" {
            confirmed = true;
        }
    }
    ch.wait_eof().map_err(|_| unknown)?;
    ch.wait_close().map_err(|_| unknown)?;
    if ch.exit_status().map_err(|_| unknown)? != 0 || !confirmed {
        return Err("服务器未确认密码修改成功。请检查密码策略和账号状态".into());
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn password_scope() {
        assert!(validate_change("prepare", true, "").is_ok());
        assert!(validate_change("prepare", false, "dummy").is_err());
        assert!(validate_change("prepare", true, " 中文:$'! ").is_ok());
        for bad in ["", "  ", "\r", "a\nroot:b", "abc\0def"] {
            assert!(validate_change("set_password", false, bad).is_err());
        }
    }
    #[test]
    fn prompt_separation() {
        for (input, expected) in [
            ("SB_READY\n", ""),
            ("SB_AUTH\n\nSB_READY\n", "fake-admin\n"),
        ] {
            let mut out = Vec::new();
            wait_ready(&mut input.as_bytes(), &mut out, Some("fake-admin")).unwrap();
            assert_eq!(out, expected.as_bytes())
        }
        for input in ["SB_DENIED\n", "SB_AUTH\nSB_AUTH\n", "", "SB_READY"] {
            assert!(wait_ready(&mut input.as_bytes(), &mut Vec::new(), Some("fake-admin")).is_err())
        }
    }
}
