import Foundation
import CryptoKit

/// 本机 axum HTTP 客户端。所有业务走 http://127.0.0.1:<port>，无 token。
final class APIClient {
    let base: String
    private let session: URLSession
    private let decoder = JSONDecoder()

    init(port: Int = 8787) {
        self.base = "http://127.0.0.1:\(port)"
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: cfg)
    }

    /// 统一解包 {ok,data} / {ok:false,error}。
    func call<T: Decodable>(_ path: String, method: String = "GET",
                            json: Encodable? = nil, headers: [String: String]? = nil) async throws -> T {
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        if let json = json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(json)
        }
        headers?.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }

        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // 尝试解析业务错误体，给出可读 message。
            if let env = try? decoder.decode(ApiEnvelope<EmptyData>.self, from: data),
               let err = env.error {
                throw err
            }
            throw ApiErrorDetail(code: "HTTP_\((resp as? HTTPURLResponse)?.statusCode ?? 0)",
                                 message: "HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)",
                                 retryable: true)
        }
        let env = try decoder.decode(ApiEnvelope<T>.self, from: data)
        guard env.ok, let value = env.data else {
            throw env.error ?? ApiErrorDetail(code: "UNKNOWN", message: "未知错误", retryable: false)
        }
        return value
    }

    /// 下载文件（NSWorkspace 打开用），返回临时文件 URL。
    func downloadToTemp(fileId: String, filename: String) async throws -> URL {
        let url = URL(string: base + "/api/files/\(fileId)/download")!
        let (data, _) = try await session.data(from: url)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: tmp.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: tmp)
        return tmp
    }

    /// tus 语义分块上传。offset 由服务端权威返回。
    func upload(fileURL: URL, progress: @escaping (Double, String) -> Void) async throws {
        let name = fileURL.lastPathComponent
        let data = try Data(contentsOf: fileURL)
        let size = Int64(data.count)
        let chunkSize: Int64 = 1024 * 1024
        let fullHash = SHA256Hex.data(data)

        progress(0, "准备上传 \(name)…")
        let initResp: UploadInitData = try await call(
            "/api/uploads/init", method: "POST",
            json: UploadInitReq(filename: name, size: size, chunkSize: chunkSize, sha256Full: fullHash)
        )

        var offset = initResp.offset
        while offset < size {
            let end = Int(min(offset + chunkSize, size))
            let chunk = data[Int(offset)..<end]
            let chunkHash = SHA256Hex.data(chunk)
            var req = URLRequest(url: URL(string: base + "/api/uploads/\(initResp.uploadId)/chunk")!)
            req.httpMethod = "PATCH"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.setValue(String(offset), forHTTPHeaderField: "Upload-Offset")
            req.setValue(String(size), forHTTPHeaderField: "Upload-Length")
            req.setValue(chunkHash, forHTTPHeaderField: "X-Chunk-SHA256")
            req.httpBody = chunk

            let (respData, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                if let env = try? decoder.decode(ApiEnvelope<EmptyData>.self, from: respData), let err = env.error {
                    throw err
                }
                throw ApiErrorDetail(code: "UPLOAD_HTTP", message: "上传失败 HTTP \(http.statusCode)", retryable: false)
            }
            let result = try decoder.decode(ApiEnvelope<UploadChunkData>.self, from: respData)
            guard let chunkData = result.data else {
                throw ApiErrorDetail(code: "UPLOAD_HTTP", message: "上传响应无数据", retryable: false)
            }
            // 服务端权威推进 offset，不自行累加。
            offset = chunkData.offset
            progress(Double(offset) / Double(max(size, 1)), "上传中 \(Int(Double(offset) / Double(max(size, 1)) * 100))%")
        }

        let _: EmptyData = try await call(
            "/api/uploads/\(initResp.uploadId)/complete", method: "POST",
            json: ["sha256_full": fullHash]
        )
        progress(1, "上传完成：\(name)")
    }
}

/// 用于 data 恒为空的响应解包。
struct EmptyData: Decodable {}

/// 轻量 SHA-256（系统 CryptoKit，无第三方依赖）。
enum SHA256Hex {
    static func data(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// CryptoKit SHA256 别名，保持调用点简洁。
private typealias SHA256 = CryptoKit.SHA256
