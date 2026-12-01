//! 文件快传：tus 语义（init → PATCH chunk → complete）。
//! 服务端权威 offset；每块 SHA-256 校验；.partial 目录；原子落盘；同名 (1)。

use std::io::Write;
use std::path::{Path, PathBuf};

use axum::extract::{Path as AxumPath, Query, State};
use axum::http::HeaderMap;
use axum::Json;
use chrono::Utc;
use protocol::{
    ApiOk, FileMeta, FilesData, UploadChunkData, UploadCompleteReq, UploadInitData,
    UploadInitReq, UploadStatusData,
};
use sha2::{Digest, Sha256};
use tracing::{info, warn};
use uuid::Uuid;

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;

fn files_dir() -> Result<PathBuf> {
    // WORKBENCH_DATA_DIR 仅供冒烟测试隔离数据；生产默认 ~/Workbench/Files。
    if let Ok(dir) = std::env::var("WORKBENCH_DATA_DIR") {
        return Ok(PathBuf::from(dir).join("Files"));
    }
    Ok(crate::db::workbench_home()?.join("Files"))
}

fn partial_dir() -> Result<PathBuf> {
    Ok(files_dir()?.join(".partial"))
}

fn timestamp() -> String {
    Utc::now().to_rfc3339()
}

fn hex_sha256(bytes: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(bytes);
    hex::encode(h.finalize())
}

/// POST /api/uploads/init
pub async fn init_upload(
    State(state): State<AppState>,
    Json(req): Json<UploadInitReq>,
) -> Result<Json<ApiOk<UploadInitData>>> {
    let id = Uuid::new_v4().to_string();
    let partial = partial_dir()?.join(&id);
    std::fs::create_dir_all(partial.parent().unwrap())?;
    std::fs::create_dir_all(&partial)?;
    // 同名冲突处理在 complete 时按日期目录加 (1)，这里只记录 filename。
    {
        let conn = state.db();
        conn.execute(
            "INSERT INTO uploads(id,filename,size,chunk_size,sha256_full,received_bytes,status,partial_path,created_at)
             VALUES(?1,?2,?3,?4,?5,0,'receiving',?6,?7)",
            rusqlite::params![id, req.filename, req.size as i64, req.chunk_size as i64,
                req.sha256_full, partial.to_string_lossy(), timestamp()],
        )?;
    }
    info!(upload_id=%id, filename=%req.filename, size=req.size, "upload init");
    Ok(Json(ApiOk::new(UploadInitData { upload_id: id, offset: 0 })))
}

/// PATCH /api/uploads/{id}/chunk —— Header: Upload-Offset / Upload-Length / X-Chunk-SHA256
pub async fn upload_chunk(
    State(state): State<AppState>,
    AxumPath(id): AxumPath<String>,
    headers: HeaderMap,
    body: axum::body::Bytes,
) -> Result<Json<ApiOk<UploadChunkData>>> {
    let (expected_offset, size, chunk_hash) = {
        let conn = state.db();
        let row: (i64, i64, i64, String) = conn
            .query_row(
                "SELECT received_bytes,size,chunk_size,partial_path FROM uploads WHERE id=?1",
                rusqlite::params![id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .map_err(|e| match e {
                rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
                other => other.into(),
            })?;
        let header_offset: i64 = headers
            .get("Upload-Offset")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse().ok())
            .ok_or_else(|| WorkbenchError::UploadOffsetMismatch { expected: row.0 as u64, got: 0 })?;
        let header_hash = headers
            .get("X-Chunk-SHA256")
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
            .to_string();
        (header_offset, row.1 as u64, (row.0 as u64, row.3, header_hash))
    };
    let (server_offset, partial_path, chunk_hash) = chunk_hash;

    if expected_offset as u64 != server_offset {
        return Err(WorkbenchError::UploadOffsetMismatch {
            expected: server_offset,
            got: expected_offset as u64,
        });
    }
    let computed = hex_sha256(&body);
    if computed != chunk_hash {
        warn!(upload_id=%id, "chunk sha256 mismatch; offset not advanced");
        return Err(WorkbenchError::UploadHashMismatch);
    }

    // 追加到 .partial/<id>/chunk-<offset>
    let chunk_path = PathBuf::from(&partial_path).join(format!("chunk-{:020}", server_offset));
    let mut f = std::fs::OpenOptions::new().create(true).append(true).open(&chunk_path)?;
    f.write_all(&body)?;
    let new_offset = server_offset + body.len() as u64;
    {
        let conn = state.db();
        conn.execute(
            "UPDATE uploads SET received_bytes=?2 WHERE id=?1",
            rusqlite::params![id, new_offset as i64],
        )?;
    }
    state.broadcast(protocol::ServerFrame::UploadProgress {
        v: protocol::PROTOCOL_VERSION,
        upload_id: id.clone(),
        received_bytes: new_offset,
        size,
        pct: new_offset.saturating_mul(100).checked_div(size).unwrap_or(100).min(100) as u8,
    });
    Ok(Json(ApiOk::new(UploadChunkData {
        upload_id: id,
        offset: new_offset,
        received_bytes: new_offset,
        sha256_chunk_ok: true,
    })))
}

/// GET /api/uploads/{id} —— 断点续传查 offset。
pub async fn upload_status(
    State(state): State<AppState>,
    AxumPath(id): AxumPath<String>,
) -> Result<Json<ApiOk<UploadStatusData>>> {
    let conn = state.db();
    let (offset, size, status): (i64, i64, String) = conn
        .query_row(
            "SELECT received_bytes,size,status FROM uploads WHERE id=?1",
            rusqlite::params![id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .map_err(|e| match e {
            rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
            other => other.into(),
        })?;
    Ok(Json(ApiOk::new(UploadStatusData {
        upload_id: id,
        offset: offset as u64,
        size: size as u64,
        status,
    })))
}

/// POST /api/uploads/{id}/complete —— 流式算全长 SHA-256，原子落盘。
pub async fn complete_upload(
    State(state): State<AppState>,
    AxumPath(id): AxumPath<String>,
    Json(req): Json<UploadCompleteReq>,
) -> Result<Json<ApiOk<FileMeta>>> {
    let (filename, partial_path, size): (String, String, i64) = {
        let conn = state.db();
        conn.query_row(
            "SELECT filename,partial_path,size FROM uploads WHERE id=?1",
            rusqlite::params![id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .map_err(|e| match e {
            rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
            other => other.into(),
        })?
    };

    // 按 offset 顺序拼接所有 chunk 并算全长哈希
    let mut hasher = Sha256::new();
    let mut total = 0u64;
    let mut paths: Vec<PathBuf> = std::fs::read_dir(&partial_path)?
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.file_name().and_then(|s| s.to_str()).map(|s| s.starts_with("chunk-")).unwrap_or(false))
        .collect();
    paths.sort();
    for p in &paths {
        let bytes = std::fs::read(p)?;
        hasher.update(&bytes);
        total += bytes.len() as u64;
    }
    let computed = hex::encode(hasher.finalize());
    if computed != req.sha256_full || total != size as u64 {
        warn!(upload_id=%id, "complete hash/length mismatch; partial retained");
        return Err(WorkbenchError::UploadHashMismatch);
    }

    // 原子落盘到 Files/YYYY-MM-DD/<filename>（同名加 (1)）
    let day = Utc::now().format("%Y-%m-%d").to_string();
    let dir = files_dir()?.join(&day);
    std::fs::create_dir_all(&dir)?;
    let final_path = unique_path(&dir, &filename);
    let tmp = final_path.with_extension(format!("partial-{}", id));
    let mut out = std::fs::OpenOptions::new().create(true).write(true).truncate(true).open(&tmp)?;
    for p in &paths {
        let mut f = std::fs::File::open(p)?;
        std::io::copy(&mut f, &mut out)?;
    }
    out.flush()?;
    std::fs::rename(&tmp, &final_path)?;

    let file_id = Uuid::new_v4().to_string();
    let ts = timestamp();
    let meta = FileMeta {
        id: file_id.clone(),
        upload_id: Some(id.clone()),
        filename: filename.clone(),
        bytes: size as u64,
        sha256: computed.clone(),
        stored_path: final_path.to_string_lossy().to_string(),
        created_at: ts.clone(),
    };
    {
        let conn = state.db();
        conn.execute(
            "INSERT INTO files(id,upload_id,filename,bytes,sha256,stored_path,created_at)
             VALUES(?1,?2,?3,?4,?5,?6,?7)",
            rusqlite::params![file_id, id, filename, size, computed, meta.stored_path, ts],
        )?;
        conn.execute("UPDATE uploads SET status='completed',completed_at=?2 WHERE id=?1",
            rusqlite::params![id, ts])?;
    }
    // 清理 .partial
    let _ = std::fs::remove_dir_all(&partial_path);
    state.broadcast(protocol::ServerFrame::FileReceived { v: protocol::PROTOCOL_VERSION, file: meta.clone() });
    info!(upload_id=%id, file_id=%file_id, filename=%meta.filename, "upload complete");
    Ok(Json(ApiOk::new(meta)))
}

fn unique_path(dir: &Path, filename: &str) -> PathBuf {
    let p = dir.join(filename);
    if !p.exists() { return p; }
    let stem = Path::new(filename).file_stem().and_then(|s| s.to_str()).unwrap_or("file");
    let ext = Path::new(filename).extension().and_then(|s| s.to_str());
    let mut n = 1;
    loop {
        let name = match ext {
            Some(e) => format!("{}({}).{}", stem, n, e),
            None => format!("{}({})", stem, n),
        };
        let candidate = dir.join(&name);
        if !candidate.exists() { return candidate; }
        n += 1;
    }
}

/// GET /api/files?limit=100 —— 收件列表。
pub async fn list_files(
    State(state): State<AppState>,
    Query(q): Query<std::collections::HashMap<String, String>>,
) -> Result<Json<ApiOk<FilesData>>> {
    let limit: i64 = q.get("limit").and_then(|s| s.parse().ok()).unwrap_or(100).min(1000);
    let conn = state.db();
    let mut stmt = conn.prepare(
        "SELECT id,upload_id,filename,bytes,sha256,stored_path,created_at FROM files ORDER BY created_at DESC LIMIT ?1",
    )?;
    let files: Vec<FileMeta> = stmt.query_map([limit], |r| {
        Ok(FileMeta {
            id: r.get(0)?, upload_id: r.get(1)?, filename: r.get(2)?, bytes: r.get::<_, i64>(3)? as u64,
            sha256: r.get(4)?, stored_path: r.get(5)?, created_at: r.get(6)?,
        })
    })?.filter_map(|r: std::result::Result<FileMeta, rusqlite::Error>| r.ok()).collect();
    Ok(Json(ApiOk::new(FilesData { files })))
}

/// GET /api/files/{id}/download —— 返回文件字节，Content-Disposition attachment（不返回 HTML）。
pub async fn download_file(
    State(state): State<AppState>,
    AxumPath(id): AxumPath<String>,
) -> Result<impl axum::response::IntoResponse> {
    let path: String = {
        let conn = state.db();
        conn.query_row("SELECT stored_path FROM files WHERE id=?1", rusqlite::params![id], |r| r.get(0))
            .map_err(|e| match e {
                rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
                other => other.into(),
            })?
    };
    let bytes = std::fs::read(&path)?;
    let filename = Path::new(&path).file_name().and_then(|s| s.to_str()).unwrap_or("download").to_string();
    Ok((
        [
            ("content-type", "application/octet-stream".to_string()),
            ("content-disposition", format!("attachment; filename*=UTF-8''{}", urlencoding::encode(&filename))),
        ],
        bytes,
    ))
}

/// DELETE /api/files/{id} —— 删除收件箱文件：先删磁盘，再删库记录。
///
/// 幂等：库中无该记录时返回 404 UPLOAD_NOT_FOUND，方便前端区分。
pub async fn delete_file(
    State(state): State<AppState>,
    AxumPath(id): AxumPath<String>,
) -> Result<Json<ApiOk<serde_json::Value>>> {
    let stored: String = {
        let conn = state.db();
        conn.query_row("SELECT stored_path FROM files WHERE id=?1", rusqlite::params![id], |r| r.get(0))
            .map_err(|e| match e {
                rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
                other => other.into(),
            })?
    };
    // 磁盘文件可能已被手动删掉，忽略 not found，但其余错误要暴露。
    match std::fs::remove_file(&stored) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            warn!(path = %stored, "stored file already gone");
        }
        Err(e) => return Err(e.into()),
    }
    let removed = {
        let conn = state.db();
        conn.execute("DELETE FROM files WHERE id=?1", rusqlite::params![id])?
    };
    info!(%id, removed, "file deleted");
    Ok(Json(ApiOk::new(serde_json::json!({ "deleted": removed }))))
}
