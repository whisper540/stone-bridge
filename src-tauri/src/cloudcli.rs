use super::*;
use std::io::ErrorKind;

fn port_unavailable(port: u16) -> std::io::Result<bool> {
    match TcpListener::bind(("127.0.0.1", port)) {
        Ok(_) => Ok(false),
        Err(e) if matches!(e.kind(), ErrorKind::AddrInUse | ErrorKind::PermissionDenied) => {
            Ok(true)
        }
        Err(e) => Err(e),
    }
}

fn choose_port(preferred: Option<u16>) -> Res<u16> {
    if let Some(port) = preferred {
        if !port_unavailable(port)? {
            return Ok(port);
        }
    }
    free_port()
}

enum ForwardStartup {
    Ready,
    PortUnavailable,
    Failed(String),
}

fn forward_startup(stderr: impl Read + Send + 'static) -> mpsc::Receiver<ForwardStartup> {
    let (send, receive) = mpsc::channel();
    thread::spawn(move || {
        let mut reader = BufReader::new(stderr);
        let mut bind_failed = false;
        let mut message = String::new();
        let mut line = String::new();
        while reader.read_line(&mut line).is_ok_and(|n| n > 0) {
            let text = line.trim_end();
            // With ExitOnForwardFailure enabled, OpenSSH reports this after binding.
            if text.starts_with("debug1: Entering interactive session.") {
                let _ = send.send(ForwardStartup::Ready);
                let _ = std::io::copy(&mut reader, &mut std::io::sink());
                return;
            }
            if text.starts_with("bind [127.0.0.1]:") {
                bind_failed = true;
            }
            if !text.starts_with("debug") && !text.is_empty() {
                message = text.to_owned();
            }
            line.clear();
        }
        let result = if bind_failed {
            ForwardStartup::PortUnavailable
        } else {
            ForwardStartup::Failed(message)
        };
        let _ = send.send(result);
    });
    receive
}

impl Link {
    fn cloudcli_alive(&mut self) -> bool {
        self.web.as_mut().is_some_and(|web| !matches!(web.0.try_wait(), Ok(Some(_))))
    }

    pub fn cloudcli_status(&mut self, preferred: Option<u16>) -> Value {
        let connected = self.cloudcli_alive();
        json!({
            "state": if connected { "connected" } else if self.web_requested { "recovering" } else { "disconnected" },
            "port": connected.then_some(self.web_port),
            "preferredPort": preferred,
            "message": self.web_error,
        })
    }

    pub fn disconnect_cloudcli(&mut self) {
        self.web_requested = false;
        self.web = None;
        self.web_port = 0;
        self.web_retry = None;
        self.web_error = None;
    }

    pub fn cloudcli_check_due(&mut self, reverse_enabled: bool, now: Instant) -> bool {
        if !self.web_requested {
            return false;
        }
        if self.cloudcli_alive() {
            return false;
        }
        self.web_retry.is_none_or(|due| now >= due)
            && (!reverse_enabled || (self.verified && self.alive()))
    }

    pub fn resume_cloudcli_after_reverse(&mut self) {
        if self.web_requested && !self.cloudcli_alive() {
            self.web_retry = None;
        }
    }
}

impl Core {
    pub fn connect_cloudcli(&self, site: &mut Site, link: &mut Link) -> Res<Value> {
        if !link.web_requested {
            let key = self.dir(site).join("client");
            if !key.exists() {
                restore_key(&self.dir(site), &site.id)?;
            }
            let _temporary_key = (!link.alive()).then(|| TemporaryKey(key));
            self.remote_on_link(site, link, "start")?;
            link.web_requested = true;
            link.web_error = None;
            self.maintain_cloudcli(site, link);
        }
        Ok(link.cloudcli_status(site.cloudcli_port))
    }

    pub fn maintain_cloudcli(&self, site: &mut Site, link: &mut Link) {
        // HTTP readiness is a startup check. A slow page must never kill a live SSH session.
        if !link.web_requested || link.cloudcli_alive() {
            return;
        }
        if let Some(mut web) = link.web.take() {
            self.connection_event(site, &format!("mapping exited: {:?}", web.0.try_wait()));
        }
        if site.enabled && (!link.verified || !link.alive()) {
            link.web_retry = None;
            link.web_error = None;
            return;
        }
        self.connection_event(site, "opening mapping");
        let reopened = (|| -> Res<()> {
            let key = self.dir(site).join("client");
            if !key.exists() {
                restore_key(&self.dir(site), &site.id)?;
            }
            let _temporary_key = (!link.alive()).then(|| TemporaryKey(key));
            self.open_cloudcli(site, link)
        })();
        let now = Instant::now();
        match reopened {
            Ok(()) => {
                link.web_error = None;
                link.web_retry = None;
                self.connection_event(site, &format!("mapping connected port={}", link.web_port));
            }
            Err(error) => {
                self.connection_event(site, "mapping failed; retry in 30s");
                link.web_error = Some(format!(
                    "{error} · {} 秒后重试",
                    CONNECTION_RETRY_INTERVAL.as_secs()
                ));
                link.web_retry = Some(now + CONNECTION_RETRY_INTERVAL);
            }
        }
    }

    fn open_cloudcli(&self, site: &mut Site, link: &mut Link) -> Res<()> {
        for attempt in 0..4 {
            let preferred = if attempt == 0 {
                (link.web_port != 0).then_some(link.web_port).or(site.cloudcli_port)
            } else {
                None
            };
            let port = choose_port(preferred)?;
            let Some(process) = self.cloudcli_forward(site, port)? else {
                continue;
            };
            if site.cloudcli_port.is_none() {
                site.cloudcli_port = Some(port);
                self.save(site)?;
            }
            link.web = Some(process);
            link.web_port = port;
            return Ok(());
        }
        Err("无法分配可用的本地 CloudCLI 端口，请稍后重试".into())
    }

    fn cloudcli_forward(&self, site: &Site, port: u16) -> Res<Option<Process>> {
        let mut process = Process(
            self.ssh(site)?
                .args([
                    "-N",
                    "-v",
                    "-o",
                    "ExitOnForwardFailure=yes",
                    "-L",
                    &format!("127.0.0.1:{port}:127.0.0.1:3001"),
                    &site.host,
                ])
                .stdin(Stdio::null())
                .stderr(Stdio::piped())
                .spawn()?,
        );
        let stderr = process.0.stderr.take().ok_or("无法读取 SSH 转发状态")?;
        let deadline = Instant::now() + Duration::from_secs(20);
        match forward_startup(stderr).recv_timeout(Duration::from_secs(15)) {
            Ok(ForwardStartup::Ready) => {}
            Ok(ForwardStartup::PortUnavailable) => return Ok(None),
            Ok(ForwardStartup::Failed(message)) if !message.is_empty() => {
                return Err(format!("本地 SSH 转发失败：{message}").into());
            }
            _ => return Err("本地 SSH 转发未能启动，请检查服务器连接".into()),
        }
        while Instant::now() < deadline && process.0.try_wait()?.is_none() {
            if web_ready(port) && process.0.try_wait()?.is_none() {
                return Ok(Some(process));
            }
            thread::sleep(Duration::from_millis(150));
        }
        Err("CloudCLI 已监听，但通过 SSH 转发访问首页超时或返回异常，请检查服务日志".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn temporary_reverse_failure_keeps_cloudcli_request_until_manual_disconnect() {
        let now = Instant::now();
        let mut link = Link {
            web_requested: true,
            web_port: 59178,
            ..Default::default()
        };
        link.stop();
        assert_eq!(link.cloudcli_status(Some(59178))["state"], "recovering");
        assert_eq!(link.web_port, 59178);
        assert!(link.reverse_retry_due(true, now));
        assert!(!link.cloudcli_check_due(true, now));
        assert!(link.cloudcli_check_due(false, now));
        link.disconnect_cloudcli();
        assert_eq!(link.cloudcli_status(Some(59178))["state"], "disconnected");
        assert!(!link.cloudcli_check_due(false, now));
        assert_eq!(link.web_port, 0);
    }

    #[test]
    fn live_mapping_never_schedules_http_rechecks() {
        #[cfg(windows)]
        let mut cmd = Command::new("more.com");
        #[cfg(not(windows))]
        let mut cmd = Command::new("cat");
        let child = cmd.stdin(Stdio::piped()).stdout(Stdio::null()).spawn().unwrap();
        let mut link = Link {
            web_requested: true,
            web: Some(Process(child)),
            ..Default::default()
        };
        let later = Instant::now() + Duration::from_secs(3600);
        assert!(!link.cloudcli_check_due(false, later));
        link.web.as_mut().unwrap().0.kill().unwrap();
        link.web.as_mut().unwrap().0.wait().unwrap();
        assert!(link.cloudcli_check_due(false, later));
        link.disconnect_cloudcli();
        assert!(!link.cloudcli_check_due(false, later));
    }

    #[test]
    fn dropped_connections_retry_immediately_then_wait_thirty_seconds_after_failure() {
        let now = Instant::now();
        let mut link = Link {
            web_requested: true,
            ..Default::default()
        };
        assert!(link.reverse_retry_due(true, now));
        assert!(link.cloudcli_check_due(false, now));
        let retry = now + CONNECTION_RETRY_INTERVAL;
        assert_eq!(retry - now, Duration::from_secs(30));
        link.retry = Some(retry);
        link.web_retry = Some(retry);
        assert!(!link.reverse_retry_due(true, retry - Duration::from_millis(1)));
        assert!(!link.cloudcli_check_due(false, retry - Duration::from_millis(1)));
        assert!(link.reverse_retry_due(true, retry));
        assert!(!link.cloudcli_check_due(true, retry));
        assert!(link.cloudcli_check_due(false, retry));
        assert!(!link.reverse_retry_due(false, retry));
        link.resume_cloudcli_after_reverse();
        assert!(link.web_retry.is_none());
    }

    #[test]
    fn occupied_preference_temporarily_uses_another_port() {
        let reserved = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let preferred = reserved.local_addr().unwrap().port();
        assert_ne!(choose_port(Some(preferred)).unwrap(), preferred);
        drop(reserved);
        assert_eq!(choose_port(Some(preferred)).unwrap(), preferred);
    }

    #[test]
    fn distinguishes_ready_forward_from_bind_and_authentication_errors() {
        let event = |output: &'static [u8]| {
            forward_startup(output)
                .recv_timeout(Duration::from_secs(2))
                .unwrap()
        };
        assert!(matches!(
            event(b"debug1: Entering interactive session.\n"),
            ForwardStartup::Ready
        ));
        assert!(matches!(
            event(b"debug1: Local forwarding listening on 127.0.0.1 port 59178.\nbind [127.0.0.1]:59178: Address already in use\nCould not request local forwarding.\n"),
            ForwardStartup::PortUnavailable
        ));
        assert!(matches!(
            event(b"Permission denied (publickey).\n"),
            ForwardStartup::Failed(message) if message.contains("publickey")
        ));
    }

    #[test]
    fn saves_and_resets_preference_in_existing_server_configuration() {
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir(&root).unwrap();
        let core = Core {
            root: root.clone(),
            bin: root.clone(),
            user: "office".into(),
            standard: true,
            links: Default::default(),
        };
        core.init_db().unwrap();
        let original = r#"{"id":"test","host":"example.invalid","user":"office","admin":"root","port":22,"remote":2222}"#;
        core.db()
            .unwrap()
            .execute("INSERT INTO sites VALUES ('test', ?1)", [original])
            .unwrap();
        let site = core.sites().unwrap().pop().unwrap();
        assert_eq!(site.cloudcli_port, None);
        let set = |local_port| {
            core.dispatch(
                "cloudcli-port",
                Input {
                    site: site.clone(),
                    local_port,
                    ..Default::default()
                },
            )
        };
        assert!(set(Some(0)).is_err());
        set(Some(59178)).unwrap();
        let saved = core.sites().unwrap().pop().unwrap();
        assert_eq!(saved.cloudcli_port, Some(59178));
        assert_eq!(saved.remote, 2222);
        set(None).unwrap();
        assert_eq!(core.sites().unwrap()[0].cloudcli_port, None);
        fs::remove_dir_all(root).unwrap();
    }
}
