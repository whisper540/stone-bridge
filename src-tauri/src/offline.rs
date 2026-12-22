use super::*;

#[test]
fn live_hardware_skips_unavailable_or_busy_tunnel() {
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
    let mut site = Site {
        id: "test".into(),
        host: "example.invalid".into(),
        user: "office".into(),
        admin: "root".into(),
        port: 22,
        remote: 2222,
        ..Default::default()
    };
    let read = |site: &Site| {
        core.dispatch("hardware-live", Input { site: site.clone(), ..Default::default() })
    };
    core.save(&site).unwrap();
    assert_eq!(read(&site).unwrap(), Value::Null);
    site.enabled = true;
    core.save(&site).unwrap();
    assert_eq!(read(&site).unwrap(), Value::Null);
    let link = core.link(&site.id);
    let busy = link.lock().unwrap();
    assert_eq!(read(&site).unwrap(), Value::Null);
    drop(busy);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn revoking_offline_removes_only_one_local_grant() {
    let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let c = Core {
        root: root.clone(),
        bin: root.clone(),
        user: "office".into(),
        standard: true,
        links: Default::default(),
    };
    c.init_db().unwrap();
    let mut rows = vec![];
    for label in ["c", "d"] {
        let s = Site {
            id: format!(
                "ob-{}",
                uuid::Uuid::new_v4().simple().to_string().get(..16).unwrap()
            ),
            label: label.into(),
            host: "example.invalid".into(),
            user: "user".into(),
            admin: "root".into(),
            port: 22,
            remote: 2222,
            enabled: true,
            public: "test".into(),
            ..Default::default()
        };
        fs::create_dir(c.dir(&s)).unwrap();
        fs::write(c.dir(&s).join("allowed"), "test").unwrap();
        c.save(&s).unwrap();
        rows.push(s);
    }
    assert!(c
        .dispatch(
            "revoke",
            Input {
                site: rows[0].clone(),
                ..Default::default()
            }
        )
        .is_err());
    let saved = c.sites().unwrap();
    assert!(saved[0].revoked && !saved[0].enabled && saved[0].public.is_empty());
    assert!(saved[1].enabled && !saved[1].revoked);
    assert!(!c.dir(&rows[0]).join("allowed").exists());
    assert!(c.dir(&rows[1]).join("allowed").exists());
    assert!(c
        .dispatch(
            "start",
            Input {
                site: rows[0].clone(),
                ..Default::default()
            }
        )
        .is_err());
    c.dispatch("all", Input::default()).unwrap();
    assert!(c.sites().unwrap().iter().all(|s| !s.enabled));
    for (position, site) in rows.iter().enumerate() {
        c.db().unwrap()
            .execute(
                "INSERT INTO site_order VALUES (?1, ?2)",
                rusqlite::params![site.id, position as i64],
            )
            .unwrap();
        c.db().unwrap()
            .execute(
                "INSERT INTO software_cache VALUES (?1, 'status', 1)",
                [&site.id],
            )
            .unwrap();
    }
    c.dispatch(
        "forget-local",
        Input {
            site: rows[0].clone(),
            ..Default::default()
        },
    )
    .unwrap();
    let remaining = c.sites().unwrap();
    assert_eq!(remaining.len(), 1);
    assert_eq!(remaining[0].id, rows[1].id);
    assert!(!c.dir(&rows[0]).exists());
    assert!(c.dir(&rows[1]).is_dir());
    for table in ["site_order", "software_cache"] {
        let id: String = c.db().unwrap()
            .query_row(&format!("SELECT id FROM {table}"), [], |row| row.get(0))
            .unwrap();
        assert_eq!(id, rows[1].id);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn server_order_survives_database_reopen_and_other_site_changes() {
    let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let core = Core {
        root: root.clone(),
        bin: root.clone(),
        user: "office".into(),
        standard: true,
        links: Default::default(),
    };
    core.db().unwrap().execute(
        "CREATE TABLE sites(id TEXT PRIMARY KEY,data TEXT NOT NULL)",
        [],
    ).unwrap();
    let site = |id: &str| Site { id: id.into(), ..Default::default() };
    for id in ["a", "b", "c"] {
        core.save(&site(id)).unwrap();
    }
    core.init_db().unwrap();
    let order = || core.sites().unwrap().into_iter().map(|site| site.id).collect::<Vec<_>>();
    assert_eq!(order(), ["a", "b", "c"]);
    core.move_site("c", "a", true).unwrap();
    core.move_site("a", "b", false).unwrap();
    core.save(&Site { enabled: true, ..site("b") }).unwrap();
    core.save(&site("d")).unwrap();
    assert!(core.move_site("c", "missing", false).is_err());
    assert_eq!(order(), ["c", "b", "a", "d"]);
    assert!(core.sites().unwrap()[1].enabled);
    fs::remove_dir_all(root).unwrap();
}
