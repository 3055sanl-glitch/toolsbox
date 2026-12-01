//! 局域网自动信任：无 token、无配对码。
//! App 只监听回环 + 本机 LAN IP，访问即视为本人设备（见 docs/risks.md 的威胁模型）。

use axum::extract::State;
use axum::Json;
use protocol::{ApiOk, AuthCheckData};

use crate::state::AppState;

/// POST /api/auth/check —— 兼容旧前端：直接返回本机 device_id，不需要任何凭据。
pub async fn auth_check(State(state): State<AppState>) -> Json<ApiOk<AuthCheckData>> {
    Json(ApiOk::new(AuthCheckData { device_id: state.device_id() }))
}
