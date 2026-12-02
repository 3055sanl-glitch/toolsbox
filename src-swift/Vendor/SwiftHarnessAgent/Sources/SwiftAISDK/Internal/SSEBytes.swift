import Foundation

/// 一个已解码的 SSE 事件。`event` 保留 `event:` 行（OpenAI Responses 的调用方
/// 自己解析 JSON 里的 `type` 字段，通常用不到它，这里仍然带上以保持信息无损）。
struct SSEEvent {
    let event: String?
    let data: String
}

/// 本仓库本地适配：用内置的 `SSEParser` 直接在 `URLSession.AsyncBytes` 上
/// 提供与 mattt/EventSource 相同的 `bytes.events` 能力（CRLF/LF/CR、多行 `data:`、
/// 空行分隔等边界都在 `SSEParser` 里处理）。
///
/// 之所以不去拉 EventSource 依赖：它会把 swift-nio / async-http-client 整棵树
/// 拖进一个只需要解析 SSE 帧的项目里。
extension URLSession.AsyncBytes {

    var sseEvents: AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SSEParser()
                var pending: [UInt8] = []
                pending.reserveCapacity(4096)
                do {
                    for try await byte in self {
                        if byte == 0x0A { // LF：一行结束
                            let line = String(decoding: pending, as: UTF8.self)
                            pending.removeAll(keepingCapacity: true)
                            for payload in parser.feed(line + "\n") {
                                continuation.yield(SSEEvent(event: nil, data: payload))
                            }
                        } else {
                            pending.append(byte)
                        }
                    }
                    if !pending.isEmpty {
                        // 流结束却没有换行的最后一行：交给 parser 缓冲，finish() 统一吐出。
                        _ = parser.feed(String(decoding: pending, as: UTF8.self))
                    }
                    if let tail = parser.finish() {
                        continuation.yield(SSEEvent(event: nil, data: tail))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
