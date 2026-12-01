//! 坚果云 WebDAV 客户端：手写 PROPFIND / PUT / GET 三动词，不引 WebDAV 库。
//! 凭据从环境变量或 Keychain 引用读取，绝不落盘到配置/日志/备份包。
//! 错误码映射见 docs/jianguoyun-spec.md 第 7 节。

use reqwest::header::{HeaderMap, HeaderValue, CONTENT_LENGTH, CONTENT_TYPE};
use reqwest::Client;
use tracing::{info, warn};

use crate::error::{Result, WorkbenchError};

pub struct WebDavClient {
    client: Client,
    endpoint: String,
    username: String,
    password: String,
}

impl WebDavClient {
    /// 凭据由调用方提供（M3 从 Keychain 读；探针从环境变量读）。
    pub fn new(endpoint: impl Into<String>, username: impl Into<String>, password: impl Into<String>) -> Result<Self> {
        let client = Client::builder()
            .timeout(std::time::Duration::from_secs(60))
            .build()
            .map_err(|e| WorkbenchError::Internal(e.to_string()))?;
        Ok(Self {
            client,
            endpoint: endpoint.into().trim_end_matches('/').to_string() + "/",
            username: username.into(),
            password: password.into(),
        })
    }

    fn url(&self, relative: &str) -> String {
        format!("{}{}", self.endpoint, relative.trim_start_matches('/'))
    }

    fn auth(&self) -> (String, String) {
        (self.username.clone(), self.password.clone())
    }

    /// 7) PROPFIND 查重 / 列目录。Depth: 1；解析 href 时防命名空间前缀差异，返回文件名列表（末段）。
    pub async fn propfind_names(&self, dir: &str) -> Result<Vec<String>> {
        let mut headers = HeaderMap::new();
        headers.insert("Depth", HeaderValue::from_static("1"));
        let resp = self
            .client
            .request(reqwest::Method::from_bytes(b"PROPFIND").unwrap(), self.url(dir))
            .headers(headers)
            .basic_auth(self.auth().0, Some(self.auth().1))
            .send()
            .await
            .map_err(map_network)?;
        let status = resp.status();
        if status == reqwest::StatusCode::UNAUTHORIZED || status == reqwest::StatusCode::FORBIDDEN {
            return Err(WorkbenchError::Keychain("WebDAV_AUTH: check app password".into()));
        }
        if status == reqwest::StatusCode::SERVICE_UNAVAILABLE {
            return Err(WorkbenchError::Internal("WEBDAV_503_BUSY: wait ~6h".into()));
        }
        if !status.is_success() {
            return Err(WorkbenchError::Internal(format!("WEBDAV_PROPFIND: HTTP {}", status)));
        }
        let xml = resp.text().await.map_err(map_network)?;
        // 极简 href 提取：抓 <...:href> 或 <href>，取路径末段；不依赖命名空间前缀。
        let mut names = Vec::new();
        for part in xml.split('<').skip(1) {
            if part.to_ascii_lowercase().starts_with("href") {
                if let Some(close) = part.find('>') {
                    let href = part[close + 1..].split('<').next().unwrap_or("").trim();
                    if let Some(name) = href.trim_end_matches('/').rsplit('/').next() {
                        let decoded = urlencoding::decode(name).unwrap_or_default().to_string();
                        if !decoded.is_empty() {
                            names.push(decoded);
                        }
                    }
                }
            }
        }
        info!(dir, count = names.len(), "PROPFIND done");
        Ok(names)
    }

    /// 8) PUT 上传。返回最终字节数。
    pub async fn put(&self, relative: &str, bytes: &[u8]) -> Result<u64> {
        let mut headers = HeaderMap::new();
        headers.insert(CONTENT_TYPE, HeaderValue::from_static("application/zip"));
        headers.insert(CONTENT_LENGTH, HeaderValue::from(bytes.len() as u64));
        let resp = self
            .client
            .put(self.url(relative))
            .headers(headers)
            .basic_auth(self.auth().0, Some(self.auth().1))
            .body(bytes.to_vec())
            .send()
            .await
            .map_err(map_network)?;
        let status = resp.status();
        match status.as_u16() {
            401 | 403 => Err(WorkbenchError::Keychain("WEBDAV_AUTH".into())),
            413 => Err(WorkbenchError::Internal("WEBDAV_413_TOO_LARGE".into())),
            429 => Err(WorkbenchError::Internal("WEBDAV_429_QUOTA".into())),
            503 => Err(WorkbenchError::Internal("WEBDAV_503_BUSY".into())),
            s if (200..299).contains(&s) => {
                info!(relative, bytes = bytes.len(), "PUT done");
                Ok(bytes.len() as u64)
            }
            s => Err(WorkbenchError::Internal(format!("NETWORK: PUT HTTP {}", s))),
        }
    }

    /// 9) GET 回执校验：比对 Content-Length；可选计算 SHA-256（流量敏感可关）。
    pub async fn get_verify(&self, relative: &str, expect_bytes: u64) -> Result<()> {
        let resp = self
            .client
            .get(self.url(relative))
            .basic_auth(self.auth().0, Some(self.auth().1))
            .send()
            .await
            .map_err(map_network)?;
        let status = resp.status();
        if status == reqwest::StatusCode::UNAUTHORIZED || status == reqwest::StatusCode::FORBIDDEN {
            return Err(WorkbenchError::Keychain("WEBDAV_AUTH".into()));
        }
        if !status.is_success() {
            return Err(WorkbenchError::Internal(format!("WEBDAV_VERIFY: HTTP {}", status)));
        }
        let content_length = resp
            .headers()
            .get(CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse::<u64>().ok())
            .unwrap_or(0);
        if content_length != expect_bytes {
            warn!(relative, content_length, expect_bytes, "WEBDAV_VERIFY length mismatch");
            return Err(WorkbenchError::Internal("WEBDAV_VERIFY: length mismatch".into()));
        }
        info!(relative, bytes = expect_bytes, "GET verify done");
        Ok(())
    }
}

fn map_network(e: reqwest::Error) -> WorkbenchError {
    WorkbenchError::Http(e)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn url_join() {
        let c = WebDavClient::new("https://dav.jianguoyun.com/dav/", "u@e.com", "p").unwrap();
        assert_eq!(c.url("WorkbenchBackups/a.zip"), "https://dav.jianguoyun.com/dav/WorkbenchBackups/a.zip");
    }
}
