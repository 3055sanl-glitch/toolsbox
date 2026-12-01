import Foundation
import CryptoKit

// MARK: - 消息正文编解码

/// 一条消息在「正文」字段里承载的内容。
///
/// 协议层（Rust `Message.body`）只有一个字符串字段，为了不动已冻结的 v1.1 协议，
/// 附件与图片用带前缀的编码塞进 body：
/// - 纯文本：原样
/// - 图片：`WBIMG1:<base64(JPEG)>`
/// - 文件：`WBFILE1:<base64(文件名)>:<base64(字节)>`
///
/// 这样对端、历史记录、WS 推送、会话摘要全都不需要改协议就能正确识别。
enum MessageBody: Equatable {
    case text(String)
    case image(Data)
    case file(name: String, data: Data)

    var byteCount: Int {
        switch self {
        case .text(let s): return s.utf8.count
        case .image(let d): return d.count
        case .file(_, let d): return d.count
        }
    }
}

enum MessageCodec {
    static let imagePrefix = "WBIMG1:"
    static let filePrefix = "WBFILE1:"
    static let encryptedPrefix = "ENC1:"

    /// 聊天里直接发文件的上限（更大的走「工具 → 文件快传」）。
    static let inlineFileLimit = 10 * 1024 * 1024

    // MARK: 编码

    static func encode(_ body: MessageBody) -> String {
        switch body {
        case .text(let s):
            return s
        case .image(let data):
            return imagePrefix + data.base64EncodedString()
        case .file(let name, let data):
            let nameB64 = Data(name.utf8).base64EncodedString()
            return filePrefix + nameB64 + ":" + data.base64EncodedString()
        }
    }

    /// 解析 body（调用前应已完成解密）。
    static func parse(_ raw: String) -> MessageBody {
        if raw.hasPrefix(imagePrefix) {
            let b64 = String(raw.dropFirst(imagePrefix.count))
            if let data = Data(base64Encoded: b64), !data.isEmpty {
                return .image(data)
            }
            return .text("[图片数据损坏]")
        }
        if raw.hasPrefix(filePrefix) {
            let rest = raw.dropFirst(filePrefix.count)
            guard let sep = rest.firstIndex(of: ":") else {
                return .text("[文件数据损坏]")
            }
            let nameB64 = String(rest[rest.startIndex..<sep])
            let dataB64 = String(rest[rest.index(after: sep)...])
            guard let nameData = Data(base64Encoded: nameB64),
                  let name = String(data: nameData, encoding: .utf8),
                  let data = Data(base64Encoded: dataB64) else {
                return .text("[文件数据损坏]")
            }
            return .file(name: name, data: data)
        }
        return .text(raw)
    }

    // MARK: 加密

    /// 是否是一条加密正文。
    static func isEncrypted(_ raw: String) -> Bool {
        raw.hasPrefix(encryptedPrefix)
    }

    /// 由口令派生 AES-256 密钥。
    /// 用 SHA-256 预哈希再走 HKDF，避免把口令直接当密钥材料。
    private static func key(for passphrase: String) -> SymmetricKey {
        let seed = Data(SHA256.hash(data: Data(passphrase.utf8)))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: seed),
            info: Data("workbench-lan-v1".utf8),
            outputByteCount: 32
        )
    }

    /// 加密正文；失败时返回 nil（调用方回退明文，不静默丢消息）。
    static func seal(_ plain: String, passphrase: String) -> String? {
        guard !passphrase.isEmpty, let data = plain.data(using: .utf8) else { return nil }
        guard let box = try? AES.GCM.seal(data, using: key(for: passphrase)),
              let combined = box.combined else { return nil }
        return encryptedPrefix + combined.base64EncodedString()
    }

    /// 解密正文；口令为空或不匹配时返回 nil。
    static func open(_ raw: String, passphrase: String) -> String? {
        guard raw.hasPrefix(encryptedPrefix), !passphrase.isEmpty else { return nil }
        let b64 = String(raw.dropFirst(encryptedPrefix.count))
        guard let combined = Data(base64Encoded: b64),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let data = try? AES.GCM.open(box, using: key(for: passphrase)),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    // MARK: 展示

    /// 把库里/网络上的原始 body 变成可渲染内容。
    /// - Parameter passphrase: 当前口令；为空表示未开启加密。
    /// - Returns: 解析结果；加密消息无法解开时返回 `.locked`。
    enum Rendered {
        case body(MessageBody)
        case locked
    }

    static func render(_ raw: String, passphrase: String?) -> Rendered {
        if isEncrypted(raw) {
            guard let pass = passphrase, let plain = open(raw, passphrase: pass) else {
                return .locked
            }
            return .body(parse(plain))
        }
        return .body(parse(raw))
    }

    /// 会话列表的一行摘要。
    static func preview(_ raw: String, passphrase: String?) -> String {
        switch render(raw, passphrase: passphrase) {
        case .locked:
            return "🔒 加密消息（口令不匹配）"
        case .body(let b):
            switch b {
            case .text(let s):
                let one = s.replacingOccurrences(of: "\n", with: " ")
                return one.isEmpty ? "暂无消息" : one
            case .image:
                return "[图片]"
            case .file(let name, _):
                return "[文件] \(name)"
            }
        }
    }
}
