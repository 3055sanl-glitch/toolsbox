import Foundation

/// 离线行政区划索引：省 / 市 / 区县 + 中心点坐标。
///
/// 数据由 `tools/gen_china_places.py` 从阿里云 DataV 行政区划 GeoJSON 生成，
/// 打包进 `Contents/Resources/china-places.json`（约 300 KB，3000+ 条）。
/// 本地搜索能稳定命中「西湖区」「都江堰市」这类区县名，断网也能用；
/// 本地查不到（国外地名等）时再退回后端 `/api/geocode`。
struct ChinaPlace: Decodable, Hashable {
    let n: String   // 名称
    let p: String   // 省
    let c: String   // 市
    let d: String   // 区县
    let x: Double   // 经度
    let y: Double   // 纬度
    let l: String   // province / city / district

    /// 「省 · 市 · 区县」去重拼串，直接给列表显示。
    var display: String {
        var parts: [String] = []
        for part in [p, c, d] where !part.isEmpty && !parts.contains(part) {
            parts.append(part)
        }
        return parts.joined(separator: " · ")
    }

    var toGeoPlace: GeoPlace {
        GeoPlace(name: n, admin1: p, admin2: c, admin3: d,
                 country: "中国", latitude: y, longitude: x,
                 display: display.isEmpty ? n : display)
    }
}

final class PlaceIndex {
    static let shared = PlaceIndex()

    private var places: [ChinaPlace] = []
    private var loaded = false

    private init() {}

    /// 数据文件位置：先找 App 包内资源，再找开发目录（`swift run` 时用）。
    private func dataURL() -> URL? {
        if let url = Bundle.main.url(forResource: "china-places", withExtension: "json") {
            return url
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/china-places.json")
        if FileManager.default.fileExists(atPath: cwd.path) { return cwd }
        // 从可执行文件往上找三级，兼容 `.build/debug` 布局
        var dir = Bundle.main.bundleURL
        for _ in 0..<4 {
            dir.deleteLastPathComponent()
            let candidate = dir.appendingPathComponent("assets/china-places.json")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let url = dataURL(), let data = try? Data(contentsOf: url) else { return }
        places = (try? JSONDecoder().decode([ChinaPlace].self, from: data)) ?? []
    }

    /// 本地模糊搜索：完全同名 > 前缀 > 包含 > 全路径包含。
    func search(_ raw: String, limit: Int = 12) -> [GeoPlace] {
        loadIfNeeded()
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 1, !places.isEmpty else { return [] }

        var scored: [(ChinaPlace, Int)] = []
        for place in places {
            var score = 0
            if place.n == q {
                score = 100
            } else if place.n.hasPrefix(q) {
                score = 80
            } else if place.n.contains(q) {
                score = 60
            } else if place.display.contains(q) {
                score = 35
            } else {
                // 去掉「区/县/市」后缀再比一次，「西湖区」也能命中「西湖」相关条目
                let stripped = q.replacingOccurrences(of: "区", with: "")
                    .replacingOccurrences(of: "县", with: "")
                    .replacingOccurrences(of: "市", with: "")
                if stripped.count >= 2 && place.n.contains(stripped) { score = 30 }
            }
            guard score > 0 else { continue }
            // 同分时区县优先（用户要的是「精确到县」）
            if place.l == "district" { score += 6 }
            else if place.l == "city" { score += 3 }
            scored.append((place, score))
        }

        scored.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0.display.count < b.0.display.count
        }
        return scored.prefix(limit).map { $0.0.toGeoPlace }
    }

    var count: Int {
        loadIfNeeded()
        return places.count
    }
}
