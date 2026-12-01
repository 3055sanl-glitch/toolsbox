//! 黄历宜忌：离线查表，运行时零 Python 依赖。
//! 数据在构建期由 MIT 的 lunar-python 生成，仓库源在 `assets/almanac/`，
//! 打包后随 .app 的 `Contents/Resources/almanac/` 分发；首次启动复制到
//! `~/Workbench/almanac/`，此后走用户目录，避免只读 bundle 与 CWD 依赖。

use axum::extract::State;
use axum::Json;
use chrono::{Datelike, NaiveDate};
use protocol::{AlmanacData, ApiOk};
use tracing::warn;

use crate::error::{Result, WorkbenchError};
use crate::state::AppState;

const MIN_YEAR: i32 = 1901;
const MAX_YEAR: i32 = 2100;

/// GET /api/almanac?date=YYYY-MM-DD —— 越界 400 ALMANAC_OUT_OF_RANGE。
/// 查表数据随前端静态分发，本端点返回契约形状与 data_version 供端侧对齐。
pub async fn get_almanac(
    State(_state): State<AppState>,
    axum::extract::Query(q): axum::extract::Query<std::collections::HashMap<String, String>>,
) -> Result<Json<ApiOk<AlmanacData>>> {
    let date = q
        .get("date")
        .cloned()
        .ok_or_else(|| WorkbenchError::AlmanacOutOfRange("date required".into()))?;
    let parsed = NaiveDate::parse_from_str(&date, "%Y-%m-%d")
        .map_err(|_| WorkbenchError::AlmanacOutOfRange(date.clone()))?;
    if parsed.year() < MIN_YEAR || parsed.year() > MAX_YEAR {
        warn!(%date, "almanac date out of range");
        return Err(WorkbenchError::AlmanacOutOfRange(date));
    }

    // 尝试从前端静态数据目录读取当日记录（服务端也放一份便于测试与端点一致性）。
    let data_version = static_data_version();
    let day = load_day(&date).unwrap_or_default();
    Ok(Json(ApiOk::new(AlmanacData {
        date,
        yi: day.yi,
        ji: day.ji,
        gan_zhi: day.gan_zhi,
        lunar: day.lunar,
        chong: day.chong,
        ji_shen: day.ji_shen,
        jie_qi: day.jie_qi,
        data_version,
    })))
}

#[derive(Default)]
struct DayData {
    yi: Vec<String>,
    ji: Vec<String>,
    gan_zhi: String,
    lunar: String,
    chong: Option<String>,
    ji_shen: Option<String>,
    jie_qi: Option<String>,
}

fn static_data_version() -> String {
    let dir = almanac_dir();
    let p = dir.join("version.json");
    {
        if let Ok(s) = std::fs::read_to_string(&p) {
            if let Ok(v) = serde_json::from_str::<serde_json::Value>(&s) {
                if let Some(ver) = v.get("data_version").and_then(|x| x.as_str()) {
                    return ver.to_string();
                }
            }
        }
    }
    "lunar-python-unbuilt".to_string()
}

/// 黄历数据目录，按优先级查找，确保「开发运行 / .app 双击 / 安装到 Applications」都能命中：
/// 1. 环境变量 `WORKBENCH_ALMANAC_DIR`（测试与自定义部署）
/// 2. 用户目录 `~/Workbench/almanac`（首次启动由 `ensure_almanac()` 从 bundle 复制）
/// 3. 可执行文件同级的 `../Resources/almanac`（.app bundle 内）
/// 4. 仓库开发目录 `assets/almanac` 或旧路径（兼容就地 cargo run）
fn almanac_dir() -> std::path::PathBuf {
    let valid = |p: &std::path::Path| p.join("version.json").exists();

    if let Ok(dir) = std::env::var("WORKBENCH_ALMANAC_DIR") {
        let p = std::path::PathBuf::from(dir);
        if valid(&p) {
            return p;
        }
    }
    if let Some(home) = dirs::home_dir() {
        let p = home.join("Workbench").join("almanac");
        if valid(&p) {
            return p;
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        // Contents/MacOS/<exe> → Contents/Resources/almanac
        if let Some(macos) = exe.parent() {
            let p = macos.parent()
                .map(|contents| contents.join("Resources").join("almanac"))
                .unwrap_or_else(|| macos.join("almanac"));
            if valid(&p) {
                return p;
            }
        }
    }
    // 开发期：CWD 可能是 src-tauri 或仓库根。
    for rel in ["assets/almanac", "../assets/almanac", "src-frontend/public/almanac"] {
        let p = std::path::PathBuf::from(rel);
        if valid(&p) {
            return p;
        }
    }
    std::path::PathBuf::from("assets/almanac")
}

/// 首次启动把 bundle 内的黄历数据复制到 `~/Workbench/almanac`，
/// 让只读的 .app 也能有可写副本，并避免每次冷启动都从 bundle 读 34MB。
pub fn ensure_almanac() -> anyhow::Result<()> {
    let Some(home) = dirs::home_dir() else { return Ok(()) };
    let target = home.join("Workbench").join("almanac");
    if target.join("version.json").exists() {
        return Ok(());
    }

    // 找到 bundle 内的源目录（不含用户目录本身，避免自我复制）。
    let mut source: Option<std::path::PathBuf> = None;
    if let Ok(dir) = std::env::var("WORKBENCH_ALMANAC_DIR") {
        let p = std::path::PathBuf::from(dir);
        if p.join("version.json").exists() { source = Some(p); }
    }
    if source.is_none() {
        if let Ok(exe) = std::env::current_exe() {
            if let Some(macos) = exe.parent() {
                if let Some(contents) = macos.parent() {
                    let p = contents.join("Resources").join("almanac");
                    if p.join("version.json").exists() { source = Some(p); }
                }
            }
        }
    }
    if source.is_none() {
        for rel in ["assets/almanac", "../assets/almanac"] {
            let p = std::path::PathBuf::from(rel);
            if p.join("version.json").exists() { source = Some(p); break; }
        }
    }

    let Some(src) = source else { return Ok(()) };
    std::fs::create_dir_all(&target)?;
    for entry in std::fs::read_dir(&src)? {
        let entry = entry?;
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) == Some("json") {
            if let Some(name) = path.file_name() {
                std::fs::copy(&path, target.join(name))?;
            }
        }
    }
    Ok(())
}

fn load_day(date: &str) -> Option<DayData> {
    // 分片命名：{decade}s.json（如 2020s.json），由 gen_almanac.py 产出。
    let year: i32 = date.get(0..4)?.parse().ok()?;
    let decade = (year / 10) * 10;
    let path = almanac_dir().join(format!("{}s.json", decade));
    let s = std::fs::read_to_string(&path).ok()?;
    let v: serde_json::Value = serde_json::from_str(&s).ok()?;
    let day = v.get(date)?;
    let arr = |k: &str| -> Vec<String> {
        day.get(k)
            .and_then(|x| x.as_array())
            .map(|a| a.iter().filter_map(|y| y.as_str().map(String::from)).collect())
            .unwrap_or_default()
    };
    let strv = |k: &str| -> Option<String> { day.get(k).and_then(|x| x.as_str()).map(String::from) };
    Some(DayData {
        yi: arr("yi"),
        ji: arr("ji"),
        // gen_almanac.py 字段：day_ganzhi / lunar_ymd / jishen / jieqi
        gan_zhi: strv("day_ganzhi").unwrap_or_default(),
        lunar: strv("lunar_ymd").or_else(|| strv("lunar")).unwrap_or_default(),
        chong: strv("chong"),
        ji_shen: strv("jishen"),
        jie_qi: strv("jieqi"),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn range_constants() {
        assert_eq!(MIN_YEAR, 1901);
        assert_eq!(MAX_YEAR, 2100);
    }
}
