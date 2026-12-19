use super::*;
fn stem(name: &str) -> String {
    let mut value = name
        .trim()
        .to_ascii_lowercase()
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|x| !x.is_empty())
        .collect::<Vec<_>>()
        .join("-");
    value.truncate(20);
    if value.is_empty() {
        "computer".to_owned()
    } else {
        value.trim_end_matches('-').to_owned()
    }
}
impl Site {
    pub fn login_command(&self) -> String {
        let (folder, name) = if !self.custom_alias.is_empty() {
            ("stone-bridge", &self.custom_alias)
        } else if self.alias.is_empty() {
            ("office-bridge", &self.id)
        } else {
            ("stone-bridge", &self.alias)
        };
        format!("ssh -F ~/.ssh/{folder}/{name}/config {name}")
    }
}
impl Core {
    pub fn reserve_name(&self, id: &str) -> Res<String> {
        let mut c = self.db()?;
        let tx = c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        tx.execute("CREATE TABLE IF NOT EXISTS aliases(num INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE,name TEXT UNIQUE)",[])?;
        let known: Option<String> =
            tx.query_row("SELECT (SELECT name FROM aliases WHERE id=?1)", [id], |r| {
                r.get(0)
            })?;
        if let Some(name) = known {
            return Ok(name);
        }
        let hostname = run(&mut command("hostname"))?;
        tx.execute("INSERT INTO aliases(id) VALUES(?1)", [id])?;
        let name = format!("{}-{:02}", stem(&hostname), tx.last_insert_rowid());
        if !checked(&name) {
            return Err("主机别名超出长度限制".into());
        }
        tx.execute("UPDATE aliases SET name=?1 WHERE id=?2", [&name, id])?;
        tx.commit()?;
        Ok(name)
    }
}
#[test]
fn stable_names() {
    let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    fs::create_dir(&root).unwrap();
    let c = Core {
        root: root.clone(),
        bin: root.clone(),
        user: "test".into(),
        standard: true,
        links: Default::default(),
    };
    let mut s: Site = serde_json::from_str(r#"{"id":"ob-123"}"#).unwrap();
    assert_eq!(
        s.login_command(),
        "ssh -F ~/.ssh/office-bridge/ob-123/config ob-123"
    );
    let first = c.reserve_name(&s.id).unwrap();
    assert!(first.ends_with("-01"));
    assert!(c.reserve_name("ob-456").unwrap().ends_with("-02"));
    assert_eq!(c.reserve_name(&s.id).unwrap(), first);
    s.alias = format!("{}-01", stem("DESKTOP-270KPLUS"));
    assert_eq!(
        s.login_command(),
        "ssh -F ~/.ssh/stone-bridge/desktop-270kplus-01/config desktop-270kplus-01"
    );
    assert_eq!(stem(" 机 器 "), "computer");
    fs::remove_dir_all(root).unwrap()
}
