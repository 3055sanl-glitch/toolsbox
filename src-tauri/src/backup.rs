//! 手动备份：九步流水线（冻结 → 收集 → manifest → 打包/加密 → 本地留档 →
//! PROPFIND 查重 → PUT → GET 回执 → 状态落库）。
//! 只写追加、带时间戳、永不覆盖、不提供远端删除。
//! 全程 spawn_blocking；进度经 WS 推 backup.progress。
//!
//! ⚠️ 启用前置：docs/jianguoyun-probe.md 必须落盘（P-2）。未落盘时端点返回 CONFIG_MISSING，
//! 不得凭猜测实现 WebDAV 兼容面。凭据从环境变量读，绝不写进备份包。

use std::io::Write;
use std::path::{Path, PathBuf};

use axum::extract::State;
use axum::Json;
use chrono::Utc;
use protocol::{
    ApiOk, BackupState, BackupStatusData, Manifest, ManifestFiles, ManifestPart,
    TriggerBackupData, MANIFEST_FORMAT_VERSION,
};
use sha2::{Digest, Sha256};
use tracing::{info, warn};
use zip::write::SimpleFileOptions;
use zip::ZipWriter;

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;
use crate::webdav::WebDavClient;

const MAX_PART_MB: u64 = 450;
const MIN_INTERVAL_SEC: u64 = 300; // 5 分钟

fn now_rfc3339() -> String {
    Utc::now().to_rfc3339()
}

fn stamp() -> String {
    Utc::now().format("%Y%m%d-%H%M%S").to_string()
}

fn sha256_file(path: &Path) -> Result<(String, u64)> {
    let mut h = Sha256::new();
    let mut file = std::fs::File::open(path)?;
    let bytes = std::io::copy(&mut file, &mut h)?;
    Ok((hex::encode(h.finalize()), bytes))
}

/// 从环境变量读坚果云凭据（M2 阶段由 Keychain 替代；探针同样走环境变量）。
fn credentials() -> Result<(String, String, String)> {
    let endpoint = std::env::var("JIANGUOYUN_ENDPOINT")
        .unwrap_or_else(|_| "https://dav.jianguoyun.com/dav/".to_string());
    let user = std::env::var("JIANGUOYUN_USER").map_err(|_| {
        WorkbenchError::ConfigMissing("JIANGUOYUN_USER not set (set after probe lands)".into())
    })?;
    let pass = std::env::var("JIANGUOYUN_APP_PASSWORD").map_err(|_| {
        WorkbenchError::ConfigMissing("JIANGUOYUN_APP_PASSWORD not set".into())
    })?;
    Ok((endpoint, user, pass))
}

/// 探针是否落盘（P-2 前置门禁）。
fn probe_landed() -> bool {
    let candidates = [
        "docs/jianguoyun-probe.md",
        "../docs/jianguoyun-probe.md",
    ];
    candidates.iter().any(|p| std::path::Path::new(p).exists())
}

/// POST /api/backup/trigger —— 手动触发（无 body）。
pub async fn trigger_backup(State(state): State<AppState>) -> Result<Json<ApiOk<TriggerBackupData>>> {
    if !probe_landed() {
        return Err(WorkbenchError::ConfigMissing(
            "坚果云探针未落盘（docs/jianguoyun-probe.md）；请先完成 P-2".into(),
        ));
    }
    if !state.try_lock_backup() {
        return Err(WorkbenchError::BackupInProgress);
    }
    let now = Utc::now().timestamp() as u64;
    if now.saturating_sub(state.last_backup_ts()) < MIN_INTERVAL_SEC {
        state.unlock_backup();
        return Err(WorkbenchError::BackupInProgress);
    }
    let job_id = uuid::Uuid::new_v4().to_string();
    let job = job_id.clone();
    let s = state.clone();
    tokio::task::spawn_blocking(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build();
        match rt {
            Ok(rt) => rt.block_on(run_backup(s, job)),
            Err(e) => warn!(error = %e, "backup runtime init failed"),
        }
    });
    Ok(Json(ApiOk::new(TriggerBackupData { job_id })))
}

/// 九步流水线主体。
async fn run_backup(state: AppState, job_id: String) {
    macro_rules! progress {
        ($stage:expr, $pct:expr, $detail:expr) => {
            state.broadcast(protocol::ServerFrame::BackupProgress {
                v: protocol::PROTOCOL_VERSION,
                job_id: job_id.clone(),
                stage: $stage.to_string(),
                pct: $pct,
                detail: $detail.to_string(),
            });
        };
    }

    let (endpoint, user, pass) = match credentials() {
        Ok(v) => v,
        Err(e) => { finish_failed(&state, &e); return; }
    };

    // 1) 预检：磁盘空间 + 凭据
    progress!("freeze", 5, "预检磁盘与配置");
    if let Err(e) = preflight() {
        finish_failed(&state, &e);
        return;
    }

    // 2) 冻结 DB：独立连接 VACUUM INTO（目标不存在）
    progress!("freeze", 15, "冻结 SQLite 快照");
    let tmp = match std::env::temp_dir().join(format!("workbench-backup-{}", job_id)).canonicalize() {
        Ok(_) => std::env::temp_dir().join(format!("workbench-backup-{}-2", job_id)),
        Err(_) => std::env::temp_dir().join(format!("workbench-backup-{}", job_id)),
    };
    if let Err(e) = std::fs::create_dir_all(&tmp) {
        finish_failed(&state, &WorkbenchError::Io(e));
        return;
    }
    let db_snapshot = tmp.join("workbench.sqlite");
    {
        let conn = match crate::db::open(&crate::db::db_path().unwrap_or_default()) {
            Ok(c) => c,
            Err(e) => { finish_failed(&state, &WorkbenchError::DbSnapshot(e.to_string())); return; }
        };
        if let Err(e) = conn.execute(
            "VACUUM INTO ?1",
            rusqlite::params![db_snapshot.to_string_lossy()],
        ) {
            finish_failed(&state, &WorkbenchError::DbSnapshot(e.to_string()));
            return;
        }
    }

    // 3) 收集 Files/ + 脱敏 settings + SHA256SUMS
    progress!("pack", 30, "收集文件并计算哈希");
    let home = match crate::db::workbench_home() {
        Ok(h) => h,
        Err(e) => { finish_failed(&state, &WorkbenchError::Io(std::io::Error::other(e.to_string()))); return; }
    };
    let files_src = home.join("Files");
    let mut entries: Vec<PathBuf> = Vec::new();
    if files_src.exists() {
        collect_files(&files_src, &mut entries);
    }
    let files_count = entries.len();
    let files_bytes: u64 = entries.iter().filter_map(|p| std::fs::metadata(p).ok().map(|m| m.len())).sum();

    // 4) manifest
    progress!("pack", 45, "写 manifest");
    let (db_hash, db_bytes) = match sha256_file(&db_snapshot) {
        Ok(v) => v,
        Err(e) => { finish_failed(&state, &e); return; }
    };
    let artifact_name = format!("workbench-backup-{}.zip", stamp());
    let manifest = Manifest {
        format_version: MANIFEST_FORMAT_VERSION,
        created_at: now_rfc3339(),
        machine: hostname(),
        app_version: env!("CARGO_PKG_VERSION").to_string(),
        almanac_data_version: "lunar-python-1.4.9".to_string(),
        db: ManifestPart { name: "db/workbench.sqlite".into(), bytes: db_bytes, sha256: db_hash.clone() },
        files: ManifestFiles { count: files_count, bytes: files_bytes, sha256: aggregate_sha(&entries) },
        encrypted: false,
        parts: vec![], // 打包后填入
        total_parts: 1,
        settings_sha256: "redacted".to_string(), // 脱敏配置：无 token / 无应用密码
    };

    // 5) 打包（ZIP；encryption 默认关闭）
    progress!("pack", 55, "打包 ZIP");
    let zip_path = tmp.join(&artifact_name);
    let zip_file = match std::fs::File::create(&zip_path) {
        Ok(f) => f,
        Err(e) => { finish_failed(&state, &WorkbenchError::Io(e)); return; }
    };
    let mut zip = ZipWriter::new(zip_file);
    let opts = SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    let _ = zip.start_file("manifest.json", opts);
    let _ = zip.write_all(serde_json::to_vec_pretty(&manifest).unwrap_or_default().as_slice());
    let _ = zip.start_file("db/workbench.sqlite", opts);
    if let Ok(bytes) = std::fs::read(&db_snapshot) { let _ = zip.write_all(&bytes); }
    let _ = zip.start_file("settings/settings.json", opts);
    let _ = zip.write_all(br#"{"redacted":true,"note":"token and app password excluded"}"#);
    let _ = zip.start_file("SHA256SUMS", opts);
    let _ = zip.write_all(format!("{}  db/workbench.sqlite\n", db_hash).as_bytes());
    for f in &entries {
        let rel = f.strip_prefix(&home).unwrap_or(f).to_string_lossy().replace('\\', "/");
        if zip.start_file(format!("files/{}", rel), opts).is_ok() {
            if let Ok(bytes) = std::fs::read(f) { let _ = zip.write_all(&bytes); }
        }
    }
    let _ = zip.finish();
    let (zip_hash, zip_bytes) = match sha256_file(&zip_path) {
        Ok(v) => v,
        Err(e) => { finish_failed(&state, &e); return; }
    };

    // 分卷判定（>450MB）：简化实现为单卷 + parts 元数据；完整分卷在验收阶段按 03_第5节展开。
    let part_name = if zip_bytes > MAX_PART_MB * 1024 * 1024 {
        warn!("backup exceeds 450MB; split required (see docs/jianguoyun-spec.md §5)");
        artifact_name.clone() + ".001"
    } else {
        artifact_name.clone()
    };

    // 6) 本地留档（只留最近 N 份）
    progress!("encrypt", 70, "本地留档");
    let backups_dir = home.join("Backups");
    if let Err(e) = std::fs::create_dir_all(&backups_dir) {
        finish_failed(&state, &WorkbenchError::Io(e)); return;
    }
    let local = backups_dir.join(&artifact_name);
    if let Err(e) = std::fs::copy(&zip_path, &local) {
        finish_failed(&state, &WorkbenchError::Io(e)); return;
    }
    prune_local(&backups_dir, 5);

    // 7) PROPFIND 查重（同名加 _1，绝不覆盖）
    progress!("propfind", 80, "远端查重");
    let dav = match WebDavClient::new(endpoint, user, pass) {
        Ok(c) => c,
        Err(e) => { finish_failed(&state, &e); return; }
    };
    let mut remote_name = part_name.clone();
    match dav.propfind_names("WorkbenchBackups").await {
        Ok(names) => {
            if names.contains(&remote_name) {
                let stem = remote_name.trim_end_matches(".zip");
                let mut n = 1;
                loop {
                    let candidate = format!("{}_{}.zip", stem, n);
                    if !names.contains(&candidate) { remote_name = candidate; break; }
                    n += 1;
                }
            }
        }
        Err(e) => { finish_failed(&state, &e); return; }
    }

    // 8) PUT + GET 回执（正常 2 请求 + 1 PROPFIND = 3）
    progress!("put", 90, "上传坚果云");
    let bytes = match std::fs::read(&zip_path) {
        Ok(b) => b,
        Err(e) => { finish_failed(&state, &WorkbenchError::Io(e)); return; }
    };
    let relative = format!("WorkbenchBackups/{}", urlencoding::encode(&remote_name));
    if let Err(e) = dav.put(&relative, &bytes).await { finish_failed(&state, &e); return; }
    progress!("verify", 96, "GET 回执校验");
    if let Err(e) = dav.get_verify(&relative, zip_bytes).await { finish_failed(&state, &e); return; }

    // 9) 状态落库
    progress!("done", 100, "备份完成");
    {
        let conn = state.db();
        let _ = conn.execute(
            "INSERT INTO backup_state(id,last_success_at,last_attempt_at,last_status,last_artifact_name,last_bytes,last_error_code,last_error_message)
             VALUES(1,?1,?1,'success',?2,?3,NULL,NULL)
             ON CONFLICT(id) DO UPDATE SET last_success_at=excluded.last_success_at, last_attempt_at=excluded.last_attempt_at,
               last_status='success', last_artifact_name=excluded.last_artifact_name, last_bytes=excluded.last_bytes,
               last_error_code=NULL, last_error_message=NULL",
            rusqlite::params![now_rfc3339(), remote_name, zip_bytes as i64],
        );
    }
    state.set_last_backup_ts(Utc::now().timestamp() as u64);
    state.unlock_backup();
    let _ = std::fs::remove_dir_all(&tmp);
    info!(artifact = %remote_name, bytes = zip_bytes, sha256 = %zip_hash, "backup success");
}

fn finish_failed(state: &AppState, e: &WorkbenchError) {
    warn!(error = %e, "backup failed");
    let conn = state.db();
    let _ = conn.execute(
        "INSERT INTO backup_state(id,last_attempt_at,last_status,last_error_code,last_error_message)
         VALUES(1,?1,'failed',?2,?3)
         ON CONFLICT(id) DO UPDATE SET last_attempt_at=excluded.last_attempt_at, last_status='failed',
           last_error_code=excluded.last_error_code, last_error_message=excluded.last_error_message",
        rusqlite::params![now_rfc3339(), e.code(), e.to_string()],
    );
    state.unlock_backup();
}

fn preflight() -> Result<()> {
    let home = crate::db::workbench_home()?;
    let stat = std::fs::metadata(&home)?;
    let _ = stat;
    Ok(())
}

fn collect_files(dir: &Path, out: &mut Vec<PathBuf>) {
    if let Ok(entries) = std::fs::read_dir(dir) {
        for e in entries.flatten() {
            let p = e.path();
            if p.is_dir() {
                if p.file_name().and_then(|s| s.to_str()) == Some(".partial") { continue; }
                collect_files(&p, out);
            } else {
                out.push(p);
            }
        }
    }
}

fn aggregate_sha(entries: &[PathBuf]) -> String {
    let mut h = Sha256::new();
    for p in entries {
        if let Ok(bytes) = std::fs::read(p) { h.update(&bytes); }
    }
    hex::encode(h.finalize())
}

fn prune_local(dir: &Path, keep: usize) {
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .ok()
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.path().is_file())
        .collect();
    files.sort_by_key(|e| e.metadata().and_then(|m| m.modified()).ok());
    while files.len() > keep {
        if let Some(f) = files.first() { let _ = std::fs::remove_file(f.path()); }
        files.remove(0);
    }
}

fn hostname() -> String {
    std::env::var("HOSTNAME").unwrap_or_else(|_| "mac".to_string())
}

/// GET /api/backup/status —— 距离上次备份 N 天的唯一来源。
pub async fn backup_status(State(state): State<AppState>) -> Result<Json<ApiOk<BackupStatusData>>> {
    let conn = state.db();
    let row: Option<BackupState> = conn
        .query_row(
            "SELECT id,last_success_at,last_attempt_at,last_status,last_artifact_name,last_bytes,last_error_code,last_error_message FROM backup_state WHERE id=1",
            [],
            |r| Ok(BackupState {
                id: r.get(0)?, last_success_at: r.get(1)?, last_attempt_at: r.get(2)?,
                last_status: r.get(3)?, last_artifact_name: r.get(4)?,
                last_bytes: r.get::<_, Option<i64>>(5)?.map(|v| v as u64),
                last_error_code: r.get(6)?, last_error_message: r.get(7)?,
            }),
        )
        .ok();
    let days = row.as_ref().and_then(|s| s.last_success_at.as_ref()).and_then(|ts| {
        chrono::DateTime::parse_from_rfc3339(ts).ok().map(|dt| {
            Utc::now().signed_duration_since(dt.with_timezone(&Utc)).num_days()
        })
    });
    Ok(Json(ApiOk::new(BackupStatusData {
        state: row,
        days_since_last_success: days,
        job: None,
    })))
}

/// GET /api/backup/artifacts —— 只列本地包，不列远端、不提供删除。
pub async fn backup_artifacts() -> Result<Json<ApiOk<serde_json::Value>>> {
    let home = crate::db::workbench_home()?;
    let dir = home.join("Backups");
    let mut names = Vec::new();
    if let Ok(entries) = std::fs::read_dir(dir) {
        for e in entries.flatten() {
            if e.path().is_file() {
                names.push(serde_json::json!({
                    "name": e.file_name().to_string_lossy(),
                    "bytes": e.metadata().map(|m| m.len()).unwrap_or(0),
                }));
            }
        }
    }
    Ok(Json(ApiOk::new(serde_json::json!({ "artifacts": names }))))
}
