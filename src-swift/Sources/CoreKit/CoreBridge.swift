import Foundation

// MARK: - C ABI 桥（跨端入口）
//
// 壳层不参与这里：这一层给的是「非 Swift 宿主」用的稳定入口。
//   Windows —— @_cdecl 导出为 .dll 的 C 符号，WinUI 3 (C#) 用 P/Invoke 调用；
//              随包分发 Swift runtime DLL（swiftCore.dll 等，工具链 -sdk Windows 时自带）。
//   Android —— swift-android-sdk 把整个 CoreKit 编成 .so；
//              JNI 包装层（Kotlin 侧）按同样的「JSON 进 / JSON 出」契约调用，
//              或直接用这些 C 符号（JNIEnv 里 dlsym）。
//
// 契约约定（为将来下沉 KMP commonMain 留的口子）：
//   - 一律 String/Int32 等基础类型，不暴露 Swift 结构体；
//   - 复杂入参出参走 JSON（键名稳定，等同 DTO 契约）；
//   - 返回的字符串由宿主调用 wb_free 释放；
//   - 这里永远不出现 SwiftUI / UIKit / AppKit / JNI 头。

/// 内核版本（宿主启动时先对一次，防止 DLL / .so 与壳层错配）。
@_cdecl("wb_core_version")
public func wb_core_version() -> Int32 { 1 }

/// 释放 wb_* 返回的字符串。
@_cdecl("wb_free")
public func wb_free(_ p: UnsafeMutablePointer<CChar>?) {
    guard let p else { return }
    free(p)
}

/// 中枢网格排版：入参 `[{"id":"todo","w":2,"h":1}, ...]`，
/// 出参 `{"todo":{"col":0,"row":0}, ...}`；解析失败返回 `{"error":"..."}`。
@_cdecl("wb_hub_pack")
public func wb_hub_pack(_ json: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    let result: String
    do {
        guard let json,
              let arr = try JSONSerialization.jsonObject(with: Data(bytes: json, count: strlen(json))) as? [[String: Any]]
        else {
            result = #"{"error":"bad input"}"#
            return result.cString()
        }
        let tiles = arr.compactMap { item -> CoreGrid.Tile? in
            guard let id = item["id"] as? String else { return nil }
            let w = (item["w"] as? NSNumber)?.intValue ?? 1
            let h = (item["h"] as? NSNumber)?.intValue ?? 1
            return CoreGrid.Tile(id: id, w: w, h: h)
        }
        let packed = CoreGrid.pack(tiles)
        let dict = Dictionary(uniqueKeysWithValues: packed.map { name, pos in
            (name, ["col": pos.col, "row": pos.row])
        })
        let out = try JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])
        result = String(data: out, encoding: .utf8) ?? #"{"error":"encode"}"#
        return result.cString()
    } catch {
        result = #"{"error":"exception"}"#
        return result.cString()
    }
}

private extension String {
    /// Swift String → malloc 出来的 C 字符串（宿主负责 wb_free）。
    func cString() -> UnsafeMutablePointer<CChar>? {
        let bytes = Array(self.utf8CString)
        let buf = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
        for (i, b) in bytes.enumerated() { buf[i] = b }
        return buf
    }
}
