import Foundation

// MARK: - 中枢网格排版内核（纯逻辑，无 UI 依赖）
//
// 这是「模型校验 + 领域计算」的第一块下沉样例：
// 输入纯粹的 tile（id + 宽高跨度），输出每个 tile 的网格坐标。
// 同一份代码将在三个平台服役：
//   macOS/iOS —— SwiftUI 壳层直接调用；
//   Android   —— Swift-Android 工具链编成 .so，经 JNI 暴露（见 CoreBridge.swift）；
//   Windows   —— @_cdecl 编成 .dll，经 P/Invoke 暴露（见 CoreBridge.swift）。
// 将来若下沉 KMP commonMain，按「JSON 进 / JSON 出」的契约用 Kotlin 重写即可。

/// 四列网格；一行固定四格。
public enum CoreGrid {
    public static let columns = 4

    /// 网格坐标（卡片左上角）。
    public struct Pos: Equatable {
        public let col: Int
        public let row: Int
        public init(col: Int, row: Int) {
            self.col = col
            self.row = row
        }
        /// 阅读顺序序号：先上后下、先左后右。拖动换位时用它判断「该插到谁前面」。
        public var order: Int { row * CoreGrid.columns + col }
    }

    /// 参与排版的一片卡：只带 id 与跨度，不带任何 UI 属性。
    public struct Tile {
        public let id: String
        public let w: Int
        public let h: Int
        public init(id: String, w: Int, h: Int) {
            self.id = id
            self.w = w
            self.h = h
        }
    }

    /// 尺寸校验与钳制（规则唯一权威）：
    /// 横向 1~4，纵向 1~2，总格数 ≤ 4（超出时保横向、压纵向）。
    public static func clampSize(w: Int, h: Int) -> (w: Int, h: Int) {
        let cw = max(1, min(4, w))
        let ch = max(1, min(2, h))
        return (cw, cw * ch > 4 ? max(1, 4 / cw) : ch)
    }

    /// 货架式装箱：按数组顺序给每片卡找第一个放得下的位置（左上角）。
    /// 返回 tile id → 坐标。空间向下无限长，永远不会失败。
    public static func pack(_ tiles: [Tile]) -> [String: Pos] {
        var used = Set<Int>()
        var out: [String: Pos] = [:]
        for tile in tiles {
            let (w, h) = clampSize(w: tile.w, h: tile.h)
            var row = 0
            loop: while true {
                if w <= Self.columns {
                    for col in 0...(Self.columns - w) {
                        var free = true
                        check: for dr in 0..<h {
                            for dc in 0..<w
                            where used.contains((row + dr) * Self.columns + col + dc) {
                                free = false
                                break check
                            }
                        }
                        if free {
                            for dr in 0..<h {
                                for dc in 0..<w { used.insert((row + dr) * Self.columns + col + dc) }
                            }
                            out[tile.id] = Pos(col: col, row: row)
                            break loop
                        }
                    }
                }
                row += 1
            }
        }
        return out
    }

    /// 占用的总行数（算容器高度用）。
    public static func rows(of positions: [String: Pos], tiles: [Tile]) -> Int {
        var bottom = 0
        for tile in tiles {
            let (w, h) = clampSize(w: tile.w, h: tile.h)
            if let p = positions[tile.id] {
                bottom = max(bottom, p.row + h)
            }
        }
        return max(bottom, 1)
    }
}
