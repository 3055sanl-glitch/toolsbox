//! 天气：Open-Meteo 预报 + 地理编码（精确到区县）+ 30 分钟 SQLite 缓存 + 断网降级。
//!
//! 位置不再写死：读 `settings` 里的 `weather_lat/weather_lon/weather_city`，
//! 三个键都是白名单设置项，用户在前端点「换地区」搜到区县后写入。
//! 出站请求仍是两条固定域名（预报 + 地理编码），不上传任何本地数据。

use axum::extract::{Query, State};
use axum::Json;
use chrono::Utc;
use protocol::{ApiOk, GeoPlace, WeatherData};
use serde::Deserialize;
use tracing::{info, warn};

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;

/// 默认位置：拉萨市中心（用户没设过任何地区时用它）。
const DEFAULT_LAT: f64 = 29.65;
const DEFAULT_LON: f64 = 91.14;
const DEFAULT_PLACE: &str = "西藏自治区 · 拉萨市";

fn http_client() -> Result<reqwest::Client> {
    reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(8))
        .build()
        .map_err(|e| WorkbenchError::Internal(e.to_string()))
}

/// 读设置里的位置；任何一项缺失或非法都退回默认拉萨。
fn read_place(state: &AppState) -> (f64, f64, String) {
    let conn = state.db();
    let get = |key: &str| -> Option<String> {
        conn.query_row(
            "SELECT value FROM settings WHERE key=?1",
            rusqlite::params![key],
            |r| r.get::<_, String>(0),
        )
        .ok()
    };
    let lat = get("weather_lat")
        .and_then(|s| s.trim().parse::<f64>().ok())
        .unwrap_or(DEFAULT_LAT);
    let lon = get("weather_lon")
        .and_then(|s| s.trim().parse::<f64>().ok())
        .unwrap_or(DEFAULT_LON);
    let place = get("weather_city")
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| DEFAULT_PLACE.to_string());
    (lat, lon, place)
}

/// GET /api/weather
/// - 命中 30 分钟缓存 → stale:false
/// - 断网且有缓存 → stale:true + fetched_at（面板显示「上次更新于」）
/// - 断网且无缓存 → 503 WEATHER_UNAVAILABLE
pub async fn get_weather(State(state): State<AppState>) -> Result<Json<ApiOk<WeatherData>>> {
    let (lat, lon, place) = read_place(&state);
    let key = format!("{lat:.4},{lon:.4}");
    let client = http_client()?;
    let url = format!(
        "https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}\
         &current=temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m&timezone=auto"
    );

    match client.get(&url).send().await {
        Ok(resp) if resp.status().is_success() => {
            let payload: serde_json::Value = resp
                .json()
                .await
                .map_err(|e| WorkbenchError::WeatherUnavailable(e.to_string()))?;
            let fetched_at = Utc::now().to_rfc3339();
            {
                let conn = state.db();
                conn.execute(
                    "INSERT INTO weather_cache(key,fetched_at,payload_json) VALUES(?1,?2,?3)
                     ON CONFLICT(key) DO UPDATE SET fetched_at=excluded.fetched_at, payload_json=excluded.payload_json",
                    rusqlite::params![key, fetched_at, payload.to_string()],
                )?;
            }
            info!(%key, %place, "weather fetched from Open-Meteo");
            Ok(Json(ApiOk::new(WeatherData {
                stale: false,
                fetched_at,
                payload,
                place,
            })))
        }
        other => {
            // 失败：读该位置的缓存降级
            let reason = match other {
                Ok(r) => format!("HTTP {}", r.status()),
                Err(e) => e.to_string(),
            };
            warn!(%reason, %key, "weather fetch failed, trying cache");
            let cached: Option<(String, String)> = {
                let conn = state.db();
                conn.query_row(
                    "SELECT fetched_at,payload_json FROM weather_cache WHERE key=?1",
                    rusqlite::params![key],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .ok()
            };
            match cached {
                Some((fetched_at, payload_json)) => {
                    if let Ok(ts) = chrono::DateTime::parse_from_rfc3339(&fetched_at) {
                        let age = Utc::now().signed_duration_since(ts.with_timezone(&Utc));
                        info!(age_sec = age.num_seconds(), "serving stale weather cache");
                    }
                    let payload: serde_json::Value = serde_json::from_str(&payload_json)
                        .unwrap_or(serde_json::Value::Null);
                    Ok(Json(ApiOk::new(WeatherData {
                        stale: true,
                        fetched_at,
                        payload,
                        place,
                    })))
                }
                None => Err(WorkbenchError::WeatherUnavailable(reason)),
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 地理编码：把用户输入的地名解析成「省 · 市 · 区县 + 经纬度」
// ---------------------------------------------------------------------------

#[derive(Debug, Deserialize)]
pub struct GeoQuery {
    /// 关键词，如「城关区」「婺源」「杭州西湖」。
    pub q: String,
    /// 返回条数，默认 8，上限 20。
    #[serde(default)]
    pub count: Option<u32>,
}

/// GET /api/geocode?q=城关区
///
/// 走 Open-Meteo Geocoding（数据源 GeoNames），返回条目里 admin1/admin2/admin3
/// 依次是省 / 地市 / 区县；拼成 `display` 直接给前端列表用。
pub async fn geocode(Query(p): Query<GeoQuery>) -> Result<Json<ApiOk<Vec<GeoPlace>>>> {
    let q = p.q.trim();
    if q.is_empty() {
        return Ok(Json(ApiOk::new(Vec::new())));
    }
    let count = p.count.unwrap_or(8).clamp(1, 20);
    let client = http_client()?;
    let resp = client
        .get("https://geocoding-api.open-meteo.com/v1/search")
        .query(&[
            ("name", q.to_string()),
            ("count", count.to_string()),
            ("language", "zh".to_string()),
            ("format", "json".to_string()),
        ])
        .send()
        .await
        .map_err(|e| WorkbenchError::WeatherUnavailable(e.to_string()))?;

    if !resp.status().is_success() {
        return Err(WorkbenchError::WeatherUnavailable(format!(
            "geocode HTTP {}",
            resp.status()
        )));
    }
    let body: serde_json::Value = resp
        .json()
        .await
        .map_err(|e| WorkbenchError::WeatherUnavailable(e.to_string()))?;

    let mut out: Vec<GeoPlace> = Vec::new();
    if let Some(arr) = body.get("results").and_then(|v| v.as_array()) {
        for item in arr {
            let s = |k: &str| {
                item.get(k)
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .trim()
                    .to_string()
            };
            let name = s("name");
            if name.is_empty() {
                continue;
            }
            let admin1 = s("admin1");
            let admin2 = s("admin2");
            let admin3 = s("admin3");
            let country = s("country");
            let lat = item.get("latitude").and_then(|v| v.as_f64());
            let lon = item.get("longitude").and_then(|v| v.as_f64());
            let (Some(latitude), Some(longitude)) = (lat, lon) else { continue };

            // 逐级拼「省 · 市 · 区县 · 名称」，重复的层级只留一次。
            let mut parts: Vec<String> = Vec::new();
            for part in [&admin1, &admin2, &admin3, &name] {
                if !part.is_empty() && !parts.iter().any(|x| x == part) {
                    parts.push(part.clone());
                }
            }
            out.push(GeoPlace {
                display: parts.join(" · "),
                name,
                admin1,
                admin2,
                admin3,
                country,
                latitude,
                longitude,
            });
        }
    }
    info!(query = %q, hits = out.len(), "geocode done");
    Ok(Json(ApiOk::new(out)))
}
