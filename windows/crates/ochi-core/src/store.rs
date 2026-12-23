use crate::classifier::classify_text;
use crate::models::{ClipKind, ClipRecord, NewClip, StorageUsage};
use chrono::Utc;
use rusqlite::{params, Connection};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use thiserror::Error;
use uuid::Uuid;

const DEFAULT_IMAGE_BUDGET_BYTES: u64 = 2_000_000_000;

#[derive(Debug, Error)]
pub enum StoreError {
    #[error("sqlite error: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

pub struct ClipStore {
    conn: Connection,
    root_dir: PathBuf,
    image_budget_bytes: u64,
    vault_expiry_hours: u64,
}

impl ClipStore {
    pub fn open(root_dir: impl AsRef<Path>) -> Result<Self, StoreError> {
        let root_dir = root_dir.as_ref().to_path_buf();
        fs::create_dir_all(root_dir.join("blobs"))?;
        let db_path = root_dir.join("clips.sqlite3");
        let conn = Connection::open(db_path)?;
        Self::init_schema(&conn)?;
        Ok(Self {
            conn,
            root_dir,
            image_budget_bytes: DEFAULT_IMAGE_BUDGET_BYTES,
            vault_expiry_hours: 12,
        })
    }

    pub fn in_memory(root_dir: impl AsRef<Path>) -> Result<Self, StoreError> {
        let root_dir = root_dir.as_ref().to_path_buf();
        fs::create_dir_all(root_dir.join("blobs"))?;
        let conn = Connection::open_in_memory()?;
        Self::init_schema(&conn)?;
        Ok(Self {
            conn,
            root_dir,
            image_budget_bytes: DEFAULT_IMAGE_BUDGET_BYTES,
            vault_expiry_hours: 12,
        })
    }

    fn init_schema(conn: &Connection) -> Result<(), StoreError> {
        conn.execute_batch(
            "
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS clips (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                text TEXT NOT NULL,
                ocr_text TEXT,
                source_app TEXT,
                blob_path TEXT,
                image_width INTEGER,
                image_height INTEGER,
                language TEXT,
                color_hex TEXT,
                pinned INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                expires_at INTEGER,
                content_hash TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_clips_updated_at ON clips(updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_clips_pinned_updated ON clips(pinned ASC, updated_at ASC);
            CREATE INDEX IF NOT EXISTS idx_clips_kind_updated ON clips(kind, updated_at DESC);
            CREATE INDEX IF NOT EXISTS idx_clips_kind_pinned_updated ON clips(kind ASC, pinned ASC, updated_at ASC);
            CREATE INDEX IF NOT EXISTS idx_clips_hash ON clips(content_hash);
            CREATE VIRTUAL TABLE IF NOT EXISTS clips_fts USING fts5(
                text,
                ocr_text,
                source_app,
                content='clips',
                content_rowid='rowid',
                tokenize='trigram'
            );
            CREATE TRIGGER IF NOT EXISTS clips_fts_ai AFTER INSERT ON clips BEGIN
                INSERT INTO clips_fts(rowid, text, ocr_text, source_app)
                VALUES (new.rowid, new.text, COALESCE(new.ocr_text, ''), COALESCE(new.source_app, ''));
            END;
            CREATE TRIGGER IF NOT EXISTS clips_fts_ad AFTER DELETE ON clips BEGIN
                INSERT INTO clips_fts(clips_fts, rowid, text, ocr_text, source_app)
                VALUES ('delete', old.rowid, old.text, COALESCE(old.ocr_text, ''), COALESCE(old.source_app, ''));
            END;
            CREATE TRIGGER IF NOT EXISTS clips_fts_au AFTER UPDATE ON clips BEGIN
                INSERT INTO clips_fts(clips_fts, rowid, text, ocr_text, source_app)
                VALUES ('delete', old.rowid, old.text, COALESCE(old.ocr_text, ''), COALESCE(old.source_app, ''));
                INSERT INTO clips_fts(rowid, text, ocr_text, source_app)
                VALUES (new.rowid, new.text, COALESCE(new.ocr_text, ''), COALESCE(new.source_app, ''));
            END;
            ",
        )?;
        // Backfill FTS5 index once when opening a pre-existing database that predates clips_fts.
        let clips_count: i64 = conn.query_row("SELECT COUNT(*) FROM clips", [], |r| r.get(0))?;
        if clips_count > 0 {
            let fts_count: i64 = conn.query_row("SELECT COUNT(*) FROM clips_fts", [], |r| r.get(0))?;
            if fts_count == 0 {
                conn.execute("INSERT INTO clips_fts(clips_fts) VALUES('rebuild')", [])?;
            }
        }
        Ok(())
    }

    pub fn blobs_dir(&self) -> PathBuf {
        self.root_dir.join("blobs")
    }

    pub fn set_image_budget(&mut self, bytes: u64) -> Result<(), StoreError> {
        self.image_budget_bytes = bytes;
        self.prune_images()
    }

    pub fn set_vault_expiry_hours(&mut self, hours: u64) -> Result<usize, StoreError> {
        self.vault_expiry_hours = hours;
        self.sweep_expired_secrets()
    }

    pub fn upsert(&mut self, input: NewClip) -> Result<ClipRecord, StoreError> {
        let now = Utc::now().timestamp_millis();
        let classified = if let Some(explicit) = input.kind {
            crate::classifier::Classification {
                kind: explicit,
                language: None,
                color_hex: None,
            }
        } else {
            classify_text(&input.text)
        };

        let hash_input = format!(
            "{}:{}:{}",
            classified.kind.as_str(),
            input.text,
            input.blob_path.as_deref().unwrap_or("")
        );
        let content_hash = format!("{:x}", Sha256::digest(hash_input.as_bytes()));

        let expires_at = if classified.kind == ClipKind::Secret && self.vault_expiry_hours > 0 {
            Some(now + (self.vault_expiry_hours as i64) * 3_600_000)
        } else {
            None
        };

        // Deduplicate by content hash: bump timestamp and refresh metadata
        let existing_id: Option<String> = self
            .conn
            .query_row(
                "SELECT id FROM clips WHERE content_hash = ?1 LIMIT 1",
                params![content_hash],
                |row| row.get(0),
            )
            .ok();

        let id = if let Some(existing_id) = existing_id {
            self.conn.execute(
                "UPDATE clips SET updated_at = ?1, source_app = COALESCE(?2, source_app), ocr_text = COALESCE(?3, ocr_text) WHERE id = ?4",
                params![now, input.source_app, input.ocr_text, existing_id],
            )?;
            existing_id
        } else {
            let new_id = Uuid::new_v4().to_string();
            self.conn.execute(
                "INSERT INTO clips (id, kind, text, ocr_text, source_app, blob_path, image_width, image_height, language, color_hex, pinned, created_at, updated_at, expires_at, content_hash)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0, ?11, ?11, ?12, ?13)",
                params![
                    new_id,
                    classified.kind.as_str(),
                    input.text,
                    input.ocr_text,
                    input.source_app,
                    input.blob_path,
                    input.image_width,
                    input.image_height,
                    classified.language,
                    classified.color_hex,
                    now,
                    expires_at,
                    content_hash
                ],
            )?;
            new_id
        };

        if classified.kind == ClipKind::Image {
            self.prune_images()?;
        }
        self.get(&id)?.ok_or_else(|| StoreError::Sql(rusqlite::Error::QueryReturnedNoRows))
    }

    pub fn get(&self, id: &str) -> Result<Option<ClipRecord>, StoreError> {
        let mut stmt = self.conn.prepare(
            "SELECT id, kind, text, ocr_text, source_app, blob_path, image_width, image_height, language, color_hex, pinned, created_at, updated_at, expires_at, content_hash
             FROM clips WHERE id = ?1",
        )?;
        let mut rows = stmt.query(params![id])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row_to_clip(row)?))
        } else {
            Ok(None)
        }
    }

    pub fn list(&self, query: Option<&str>, kind: Option<ClipKind>, pinned_only: bool, limit: usize) -> Result<Vec<ClipRecord>, StoreError> {
        let q = query.map(str::trim).filter(|s| !s.is_empty());
        let mut sql = String::from(
            "SELECT id, kind, text, ocr_text, source_app, blob_path, image_width, image_height, language, color_hex, pinned, created_at, updated_at, expires_at, content_hash
             FROM clips WHERE 1=1",
        );
        let mut bind_values: Vec<rusqlite::types::Value> = Vec::new();

        if pinned_only {
            sql.push_str(" AND pinned = 1");
        }
        if let Some(k) = kind {
            sql.push_str(" AND kind = ?");
            bind_values.push(rusqlite::types::Value::Text(k.as_str().to_string()));
        }
        if let Some(pattern) = q {
            if let Some(fts_query) = build_fts_query(pattern) {
                sql.push_str(" AND rowid IN (SELECT rowid FROM clips_fts WHERE clips_fts MATCH ?)");
                bind_values.push(rusqlite::types::Value::Text(fts_query));
            } else {
                let like = format!("%{}%", pattern.to_lowercase());
                sql.push_str(" AND (lower(text) LIKE ? OR lower(COALESCE(ocr_text, '')) LIKE ? OR lower(COALESCE(source_app, '')) LIKE ?)");
                bind_values.push(rusqlite::types::Value::Text(like.clone()));
                bind_values.push(rusqlite::types::Value::Text(like.clone()));
                bind_values.push(rusqlite::types::Value::Text(like));
            }
        }

        sql.push_str(" ORDER BY pinned DESC, updated_at DESC, rowid DESC LIMIT ?");
        bind_values.push(rusqlite::types::Value::Integer(limit as i64));

        let mut stmt = self.conn.prepare_cached(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(bind_values), row_to_clip)?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn set_pinned(&mut self, id: &str, pinned: bool) -> Result<bool, StoreError> {
        let changed = self.conn.execute(
            "UPDATE clips SET pinned = ?1 WHERE id = ?2",
            params![i32::from(pinned), id],
        )?;
        Ok(changed > 0)
    }

    pub fn update_text(&mut self, id: &str, new_text: &str) -> Result<Option<ClipRecord>, StoreError> {
        let classified = classify_text(new_text);
        let now = Utc::now().timestamp_millis();
        self.conn.execute(
            "UPDATE clips SET text = ?1, kind = ?2, language = ?3, color_hex = ?4, updated_at = ?5 WHERE id = ?6",
            params![
                new_text,
                classified.kind.as_str(),
                classified.language,
                classified.color_hex,
                now,
                id
            ],
        )?;
        self.get(id)
    }

    pub fn set_ocr_text(&mut self, id: &str, ocr_text: &str) -> Result<(), StoreError> {
        self.conn.execute(
            "UPDATE clips SET ocr_text = ?1 WHERE id = ?2",
            params![ocr_text, id],
        )?;
        Ok(())
    }

    pub fn delete(&mut self, id: &str) -> Result<bool, StoreError> {
        let blob: Option<String> = self
            .conn
            .query_row("SELECT blob_path FROM clips WHERE id = ?1", params![id], |r| r.get(0))
            .ok()
            .flatten();
        let changed = self.conn.execute("DELETE FROM clips WHERE id = ?1", params![id])?;
        if let Some(blob_path) = blob {
            let _ = fs::remove_file(blob_path);
        }
        Ok(changed > 0)
    }

    pub fn sweep_expired_secrets(&mut self) -> Result<usize, StoreError> {
        let now = Utc::now().timestamp_millis();
        let count = self.conn.execute(
            "DELETE FROM clips WHERE kind = 'secret' AND expires_at IS NOT NULL AND expires_at <= ?1",
            params![now],
        )?;
        Ok(count)
    }

    pub fn erase_vault(&mut self) -> Result<usize, StoreError> {
        let count = self.conn.execute("DELETE FROM clips WHERE kind = 'secret'", [])?;
        Ok(count)
    }

    pub fn wipe_all(&mut self) -> Result<(), StoreError> {
        self.conn.execute("DELETE FROM clips", [])?;
        let blobs = self.blobs_dir();
        if blobs.exists() {
            for entry in fs::read_dir(&blobs)?.flatten() {
                let _ = fs::remove_file(entry.path());
            }
        }
        Ok(())
    }

    pub fn storage_usage(&self, capture_dir: Option<&Path>) -> StorageUsage {
        let db_bytes = fs::metadata(self.root_dir.join("clips.sqlite3"))
            .map(|m| m.len())
            .unwrap_or(0);
        let blob_bytes = dir_size(&self.blobs_dir());
        let capture_bytes = capture_dir.map(dir_size).unwrap_or(0);
        let clip_count: usize = self
            .conn
            .query_row("SELECT COUNT(*) FROM clips", [], |r| r.get::<_, i64>(0))
            .unwrap_or(0) as usize;
        let secret_count: usize = self
            .conn
            .query_row("SELECT COUNT(*) FROM clips WHERE kind = 'secret'", [], |r| r.get::<_, i64>(0))
            .unwrap_or(0) as usize;
        StorageUsage {
            total_bytes: db_bytes + blob_bytes + capture_bytes,
            db_bytes,
            blob_bytes,
            capture_bytes,
            clip_count,
            secret_count,
        }
    }

    /// Only images are pruned, oldest first and by size. The newest always stays.
    fn prune_images(&mut self) -> Result<(), StoreError> {
        let mut stmt = self.conn.prepare(
            "SELECT id, blob_path FROM clips WHERE kind = 'image' AND pinned = 0 ORDER BY updated_at DESC, rowid DESC",
        )?;
        let images: Vec<(String, Option<String>)> = stmt
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<Result<_, _>>()?;
        drop(stmt);
        let mut used = 0u64;
        for (index, (id, blob)) in images.into_iter().enumerate() {
            used += blob
                .as_deref()
                .and_then(|path| fs::metadata(path).ok())
                .map_or(0, |meta| meta.len());
            if index > 0 && used > self.image_budget_bytes {
                self.delete(&id)?;
            }
        }
        Ok(())
    }
}

fn row_to_clip(row: &rusqlite::Row<'_>) -> rusqlite::Result<ClipRecord> {
    let kind_str: String = row.get(1)?;
    Ok(ClipRecord {
        id: row.get(0)?,
        kind: ClipKind::parse(&kind_str),
        text: row.get(2)?,
        ocr_text: row.get(3)?,
        source_app: row.get(4)?,
        blob_path: row.get(5)?,
        image_width: row.get(6)?,
        image_height: row.get(7)?,
        language: row.get(8)?,
        color_hex: row.get(9)?,
        pinned: row.get::<_, i32>(10)? != 0,
        created_at: row.get(11)?,
        updated_at: row.get(12)?,
        expires_at: row.get(13)?,
        content_hash: row.get(14)?,
    })
}

fn build_fts_query(pattern: &str) -> Option<String> {
    if pattern.chars().count() < 3 {
        return None;
    }
    let escaped = pattern.replace('"', "\"\"");
    Some(format!("\"{escaped}\""))
}

fn dir_size(dir: &Path) -> u64 {
    let Ok(entries) = fs::read_dir(dir) else {
        return 0;
    };
    entries
        .flatten()
        .map(|e| {
            let path = e.path();
            if path.is_dir() {
                dir_size(&path)
            } else {
                fs::metadata(path).map(|m| m.len()).unwrap_or(0)
            }
        })
        .sum()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upserts_deduplicates_searches_and_pins_clips() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = ClipStore::in_memory(dir.path()).unwrap();

        let a = store
            .upsert(NewClip {
                kind: None,
                text: "https://github.com/vosamoilenko/ochi".into(),
                ocr_text: None,
                source_app: Some("chrome.exe".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            })
            .unwrap();
        assert_eq!(a.kind, ClipKind::Link);

        let b = store
            .upsert(NewClip {
                kind: None,
                text: "#E0A32E".into(),
                ocr_text: None,
                source_app: Some("Code.exe".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            })
            .unwrap();
        assert_eq!(b.kind, ClipKind::Color);

        // Duplicate bumps existing item instead of inserting a second row
        let a_again = store
            .upsert(NewClip {
                kind: None,
                text: "https://github.com/vosamoilenko/ochi".into(),
                ocr_text: None,
                source_app: None,
                blob_path: None,
                image_width: None,
                image_height: None,
            })
            .unwrap();
        assert_eq!(a.id, a_again.id);

        store.set_pinned(&b.id, true).unwrap();
        let all = store.list(None, None, false, 20).unwrap();
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].id, b.id);

        let search = store.list(Some("vosamoilenko"), None, false, 20).unwrap();
        assert_eq!(search.len(), 1);
        assert_eq!(search[0].id, a.id);
    }

    fn clip(kind: ClipKind, text: &str, blob_path: Option<String>) -> NewClip {
        NewClip {
            kind: Some(kind),
            text: text.into(),
            ocr_text: None,
            source_app: None,
            blob_path,
            image_width: None,
            image_height: None,
        }
    }

    #[test]
    fn keeps_all_text_and_prunes_only_images_past_the_budget() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = ClipStore::in_memory(dir.path()).unwrap();
        store.set_image_budget(300).unwrap();

        for i in 0..300 {
            store.upsert(clip(ClipKind::Text, &format!("note #{i}"), None)).unwrap();
        }
        let mut paths = Vec::new();
        for i in 0..6 {
            let path = store.blobs_dir().join(format!("{i}.png"));
            fs::write(&path, [0u8; 100]).unwrap();
            let record = store
                .upsert(clip(ClipKind::Image, "", Some(path.to_string_lossy().into_owned())))
                .unwrap();
            if i == 0 {
                store.set_pinned(&record.id, true).unwrap();
            }
            paths.push(path);
        }

        assert_eq!(store.list(None, Some(ClipKind::Text), false, 1000).unwrap().len(), 300);
        let kept: Vec<bool> = paths.iter().map(|p| p.exists()).collect();
        assert_eq!(kept, [true, false, false, true, true, true]); // pinned + the newest 300 bytes
        assert_eq!(store.list(None, Some(ClipKind::Image), false, 50).unwrap().len(), 4);
    }

    #[test]
    fn settings_saved_before_the_image_budget_still_load() {
        let mut json = serde_json::to_value(crate::models::AppSettings::default()).unwrap();
        let map = json.as_object_mut().unwrap();
        map.remove("imageStorageGb");
        map.insert("retentionPerKind".into(), 120.into());
        let settings: crate::models::AppSettings = serde_json::from_value(json).unwrap();
        assert_eq!(settings.image_storage_gb, 2);
    }
}
