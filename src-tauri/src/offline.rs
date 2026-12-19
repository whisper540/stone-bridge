use super::*;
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
    c.db()
        .unwrap()
        .execute(
            "CREATE TABLE sites(id TEXT PRIMARY KEY,data TEXT NOT NULL)",
            [],
        )
        .unwrap();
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
    fs::remove_dir_all(root).unwrap();
}
