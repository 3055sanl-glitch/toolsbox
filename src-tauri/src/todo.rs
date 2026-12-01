//! 待办事项：SQLite CRUD + 软删除 + updated_at 乐观锁 + WS 广播。
//! 冲突用 409 TODO_CONFLICT 返回库中当前对象，由用户裁决（不上 CRDT）。

use axum::extract::{Path, State};
use axum::Json;
use chrono::Utc;
use protocol::{ApiOk, Todo, TodoCreateReq, TodoPatchReq};
use uuid::Uuid;

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;

fn now() -> String {
    Utc::now().to_rfc3339()
}

fn row_to_todo(row: &rusqlite::Row<'_>) -> rusqlite::Result<Todo> {
    let done: i32 = row.get(3)?;
    Ok(Todo {
        id: row.get(0)?,
        title: row.get(1)?,
        due: row.get(2)?,
        done: done != 0,
        created_at: row.get(4)?,
        updated_at: row.get(5)?,
        sort: row.get(6)?,
        deleted_at: row.get(7)?,
    })
}

/// GET /api/todos —— 默认不含软删除项。
pub async fn list_todos(
    State(state): State<AppState>,
    axum::extract::Query(q): axum::extract::Query<std::collections::HashMap<String, String>>,
) -> Result<Json<ApiOk<Vec<Todo>>>> {
    let include_deleted = q.get("include_deleted").map(|s| s == "1").unwrap_or(false);
    let conn = state.db();
    let sql = if include_deleted {
        "SELECT id,title,due,done,created_at,updated_at,sort,deleted_at FROM todos ORDER BY sort,created_at"
    } else {
        "SELECT id,title,due,done,created_at,updated_at,sort,deleted_at FROM todos WHERE deleted_at IS NULL ORDER BY sort,created_at"
    };
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_map([], row_to_todo)?;
    let mut todos = Vec::new();
    for r in rows {
        todos.push(r?);
    }
    Ok(Json(ApiOk::new(todos)))
}

/// POST /api/todos —— 新增。
pub async fn create_todo(
    State(state): State<AppState>,
    Json(req): Json<TodoCreateReq>,
) -> Result<Json<ApiOk<Todo>>> {
    let id = Uuid::new_v4().to_string();
    let ts = now();
    {
        let conn = state.db();
        conn.execute(
            "INSERT INTO todos(id,title,due,done,created_at,updated_at,sort,deleted_at)
             VALUES(?1,?2,?3,0,?4,?4,?5,NULL)",
            rusqlite::params![id, req.title, req.due, ts, req.sort.unwrap_or(0.0)],
        )?;
    }
    let todo = Todo {
        id: id.clone(),
        title: req.title,
        due: req.due,
        done: false,
        created_at: ts.clone(),
        updated_at: ts,
        sort: req.sort.unwrap_or(0.0),
        deleted_at: None,
    };
    broadcast_todo(&state, "upsert", &todo);
    Ok(Json(ApiOk::new(todo)))
}

/// PATCH /api/todos/{id} —— 乐观锁：updated_at 落后则 409 返回当前对象。
pub async fn patch_todo(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Json(req): Json<TodoPatchReq>,
) -> Result<Json<ApiOk<Todo>>> {
    let current: Todo = {
        let conn = state.db();
        conn.query_row(
            "SELECT id,title,due,done,created_at,updated_at,sort,deleted_at FROM todos WHERE id=?1",
            rusqlite::params![id],
            row_to_todo,
        )
        .map_err(|e| match e {
            rusqlite::Error::QueryReturnedNoRows => WorkbenchError::UploadNotFound(id.clone()),
            other => other.into(),
        })?
    };
    if req.updated_at != current.updated_at {
        // 409 + 库中当前对象，由用户裁决（不上 CRDT）。
        return Err(WorkbenchError::TodoConflict(Some(
            serde_json::to_value(&current).unwrap_or(serde_json::Value::Null),
        )));
    }

    let ts = now();
    let title = req.title.unwrap_or(current.title);
    let due = match req.due {
        Some(v) => v,
        None => current.due,
    };
    let done = req.done.unwrap_or(current.done);
    let sort = req.sort.unwrap_or(current.sort);
    {
        let conn = state.db();
        conn.execute(
            "UPDATE todos SET title=?2,due=?3,done=?4,sort=?5,updated_at=?6 WHERE id=?1",
            rusqlite::params![id, title, due, done as i32, sort, ts],
        )?;
    }
    let todo = Todo {
        id: id.clone(),
        title,
        due,
        done,
        created_at: current.created_at,
        updated_at: ts,
        sort,
        deleted_at: current.deleted_at,
    };
    broadcast_todo(&state, "upsert", &todo);
    Ok(Json(ApiOk::new(todo)))
}

/// DELETE /api/todos/{id} —— 软删除（写 deleted_at，不物理删）。
pub async fn delete_todo(
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> Result<Json<ApiOk<serde_json::Value>>> {
    let ts = now();
    {
        let conn = state.db();
        conn.execute(
            "UPDATE todos SET deleted_at=?2, updated_at=?2 WHERE id=?1 AND deleted_at IS NULL",
            rusqlite::params![id, ts],
        )?;
    }
    // 广播一个带 deleted_at 的对象，前端据此移除。
    let todo = Todo {
        id: id.clone(),
        title: String::new(),
        due: None,
        done: false,
        created_at: ts.clone(),
        updated_at: ts.clone(),
        sort: 0.0,
        deleted_at: Some(ts),
    };
    broadcast_todo(&state, "delete", &todo);
    Ok(Json(ApiOk::new(serde_json::json!({"deleted": id}))))
}

fn broadcast_todo(state: &AppState, op: &str, todo: &Todo) {
    state.broadcast(protocol::ServerFrame::TodoChanged {
        v: protocol::PROTOCOL_VERSION,
        op: op.to_string(),
        todo: todo.clone(),
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::Request;
    use rusqlite::Connection;
    use tower::ServiceExt;

    async fn app() -> axum::Router {
        let conn = Connection::open_in_memory().unwrap();
        crate::db::migrate(&conn).unwrap();
        let state = AppState::new(conn, "t".into(), "测试机".into());
        crate::server::router_with_business(state)
    }

    #[tokio::test]
    async fn todo_crud_and_soft_delete() {
        let app = app().await;
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/todos")
                    .method("POST")
                    .header("Authorization", "Bearer t")
                    .header("content-type", "application/json")
                    .body(Body::from(r#"{"title":"测试待办","due":null,"sort":1}"#))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), 200);
        let body = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
        let id = v["data"]["id"].as_str().unwrap();
        let updated_at = v["data"]["updated_at"].as_str().unwrap();

        // 列表能看到
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/todos")
                    .header("Authorization", "Bearer t")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let body = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(v["data"].as_array().unwrap().len(), 1);

        // 乐观锁：错误 updated_at -> 409
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/todos/{}", id))
                    .method("PATCH")
                    .header("Authorization", "Bearer t")
                    .header("content-type", "application/json")
                    .body(Body::from(
                        r#"{"done":true,"updated_at":"2000-01-01T00:00:00Z"}"#,
                    ))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), 409);
        let _ = updated_at;

        // 软删后列表为空
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/todos/{}", id))
                    .method("DELETE")
                    .header("Authorization", "Bearer t")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), 200);
        let resp = app
            .oneshot(
                Request::builder()
                    .uri("/api/todos")
                    .header("Authorization", "Bearer t")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let body = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(v["data"].as_array().unwrap().len(), 0);
    }
}
