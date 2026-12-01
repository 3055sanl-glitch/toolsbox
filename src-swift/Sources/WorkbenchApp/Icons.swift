import SwiftUI

/// 全矢量图标：所有图形均由 `Path` 贝塞尔曲线绘制，零图片资源依赖。
/// 每个图标在 24×24 的坐标系内定义，渲染时按目标尺寸等比缩放。
enum Icon {
    case chat, contacts, grid, settings
    case plus, search, send, paperclip
    case todo, weather, almanac, transfer, backup
    case device, group, back, chevron, check, close, chevronDown
    case folder, circle, shield, smile, trash, refresh, wifi, sparkles, logo, copy
    case photo, lock, bell, memo, list, download, play, music
    case eye, eyeOff, rss, cpu, book, upArrow, downArrow, archive, external, drag
    case reader, coolapk, info

    /// 在给定尺寸内绘制；描边取前景色，填充型图形同样取前景色。
    func body(size: CGFloat) -> some View {
        IconCanvas(icon: self)
            .frame(width: size, height: size)
    }
}

// MARK: - 渲染

private struct IconPart {
    let path: Path
    let filled: Bool
    let lineWidth: CGFloat
    let evenOdd: Bool

    init(_ p: Path, filled: Bool = false, lineWidth: CGFloat = 1.9, evenOdd: Bool = false) {
        self.path = p
        self.filled = filled
        self.lineWidth = lineWidth
        self.evenOdd = evenOdd
    }
}

private struct IconCanvas: View {
    let icon: Icon

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, spec in
                    let shape = RawPathShape(path: spec.path)
                    if spec.filled {
                        shape.fill(.foreground, style: FillStyle(eoFill: spec.evenOdd, antialiased: true))
                    } else {
                        shape.stroke(
                            .foreground,
                            style: StrokeStyle(lineWidth: spec.lineWidth, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
            }
            .frame(width: 24, height: 24)
            .scaleEffect(s / 24, anchor: .center)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: 图形定义

    private var parts: [IconPart] {
        switch icon {
        case .chat:
            var p = Path()
            p.addRoundedRect(in: CGRect(x: 2.8, y: 4.2, width: 18.4, height: 12.6),
                             cornerSize: CGSize(width: 5, height: 5))
            p.move(to: CGPoint(x: 8.2, y: 16.4))
            p.addLine(to: CGPoint(x: 7.0, y: 20.6))
            p.addLine(to: CGPoint(x: 12.6, y: 16.4))
            return [IconPart(p)]

        case .contacts:
            var head = Path()
            head.addEllipse(in: CGRect(x: 6.2, y: 5.0, width: 5.6, height: 5.6))
            var shoulders = Path()
            shoulders.move(to: CGPoint(x: 3.4, y: 18.6))
            shoulders.addCurve(to: CGPoint(x: 14.6, y: 18.6),
                               control1: CGPoint(x: 3.6, y: 12.4),
                               control2: CGPoint(x: 14.4, y: 12.4))
            var head2 = Path()
            head2.addEllipse(in: CGRect(x: 14.4, y: 7.2, width: 4.4, height: 4.4))
            var body2 = Path()
            body2.move(to: CGPoint(x: 15.6, y: 15.2))
            body2.addCurve(to: CGPoint(x: 20.8, y: 18.4),
                           control1: CGPoint(x: 18.2, y: 14.4),
                           control2: CGPoint(x: 20.4, y: 15.8))
            return [IconPart(head), IconPart(shoulders), IconPart(head2), IconPart(body2)]

        case .grid:
            var p = Path()
            p.addRoundedRect(in: CGRect(x: 3.2, y: 3.2, width: 7.4, height: 7.4), cornerSize: CGSize(width: 2.2, height: 2.2))
            p.addRoundedRect(in: CGRect(x: 13.4, y: 3.2, width: 7.4, height: 7.4), cornerSize: CGSize(width: 2.2, height: 2.2))
            p.addRoundedRect(in: CGRect(x: 3.2, y: 13.4, width: 7.4, height: 7.4), cornerSize: CGSize(width: 2.2, height: 2.2))
            p.addRoundedRect(in: CGRect(x: 13.4, y: 13.4, width: 7.4, height: 7.4), cornerSize: CGSize(width: 2.2, height: 2.2))
            return [IconPart(p)]

        case .settings:
            var gear = Path()
            let teeth = 8
            let step = 2 * Double.pi / Double(teeth)
            let rOuter = 10.4, rInner = 7.9
            func pt(_ r: Double, _ a: Double) -> CGPoint {
                CGPoint(x: 12 + cos(a) * r, y: 12 + sin(a) * r)
            }
            for i in 0..<teeth {
                let a = Double(i) * step - .pi / 2
                let w = step * 0.21
                let g = step * 0.15
                let points = [
                    pt(rInner, a - w - g), pt(rOuter, a - w),
                    pt(rOuter, a + w), pt(rInner, a + w + g)
                ]
                if i == 0 { gear.move(to: points[0]) } else { gear.addLine(to: points[0]) }
                for q in points.dropFirst() { gear.addLine(to: q) }
            }
            gear.closeSubpath()
            var hole = Path()
            hole.addEllipse(in: CGRect(x: 8.6, y: 8.6, width: 6.8, height: 6.8))
            gear.addPath(hole)
            return [IconPart(gear, filled: true, evenOdd: true)]

        case .plus:
            var p = Path()
            p.move(to: CGPoint(x: 12, y: 5)); p.addLine(to: CGPoint(x: 12, y: 19))
            p.move(to: CGPoint(x: 5, y: 12)); p.addLine(to: CGPoint(x: 19, y: 12))
            return [IconPart(p, lineWidth: 2.0)]

        case .search:
            var p = Path()
            p.addEllipse(in: CGRect(x: 3.6, y: 3.6, width: 12.4, height: 12.4))
            p.move(to: CGPoint(x: 15.2, y: 15.2)); p.addLine(to: CGPoint(x: 20.4, y: 20.4))
            return [IconPart(p)]

        case .send:
            var p = Path()
            p.move(to: CGPoint(x: 12, y: 19.4)); p.addLine(to: CGPoint(x: 12, y: 5.2))
            p.move(to: CGPoint(x: 6.2, y: 10.8)); p.addLine(to: CGPoint(x: 12, y: 5.0))
            p.addLine(to: CGPoint(x: 17.8, y: 10.8))
            return [IconPart(p, lineWidth: 2.1)]

        case .paperclip:
            // 重绘：经典回形针（三段竖向线 + 上下两个 U 形），整体倾斜 45°，
            // 端点全部圆头、曲率连续，16pt 下也不糊成一团。
            var clip = Path()
            clip.move(to: CGPoint(x: 8.7, y: 6.4))
            clip.addLine(to: CGPoint(x: 8.7, y: 16.4))
            clip.addCurve(to: CGPoint(x: 15.3, y: 16.4),
                          control1: CGPoint(x: 8.7, y: 20.3), control2: CGPoint(x: 15.3, y: 20.3))
            clip.addLine(to: CGPoint(x: 15.3, y: 6.6))
            clip.addCurve(to: CGPoint(x: 12.0, y: 6.6),
                          control1: CGPoint(x: 15.3, y: 2.8), control2: CGPoint(x: 12.0, y: 2.8))
            clip.addLine(to: CGPoint(x: 12.0, y: 13.6))
            let spin = CGAffineTransform(translationX: 12, y: 12)
                .rotated(by: .pi / 4)
                .translatedBy(x: -12, y: -12)
            return [IconPart(clip.applying(spin), lineWidth: 1.75)]

        // MARK: 口令显隐 / 订阅 / 监控 / 阅读 / 归档

        case .eye:
            var outline = Path()
            outline.move(to: CGPoint(x: 2.8, y: 12))
            outline.addQuadCurve(to: CGPoint(x: 21.2, y: 12), control: CGPoint(x: 12, y: 3.6))
            outline.addQuadCurve(to: CGPoint(x: 2.8, y: 12), control: CGPoint(x: 12, y: 20.4))
            var pupil = Path()
            pupil.addEllipse(in: CGRect(x: 9.4, y: 9.4, width: 5.2, height: 5.2))
            return [IconPart(outline, lineWidth: 1.7), IconPart(pupil, filled: true)]

        case .eyeOff:
            var outline = Path()
            outline.move(to: CGPoint(x: 2.8, y: 12))
            outline.addQuadCurve(to: CGPoint(x: 21.2, y: 12), control: CGPoint(x: 12, y: 3.6))
            outline.addQuadCurve(to: CGPoint(x: 2.8, y: 12), control: CGPoint(x: 12, y: 20.4))
            var slash = Path()
            slash.move(to: CGPoint(x: 4.2, y: 20.0))
            slash.addLine(to: CGPoint(x: 19.8, y: 4.2))
            return [IconPart(outline, lineWidth: 1.7), IconPart(slash, lineWidth: 1.8)]

        case .rss:
            // 以左下角 (6,18) 为圆心的两段 1/4 圆弧 + 原点，标准 RSS 标记。
            var arcs = Path()
            arcs.addArc(center: CGPoint(x: 6, y: 18), radius: 5.2,
                        startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            arcs.addArc(center: CGPoint(x: 6, y: 18), radius: 10.4,
                        startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            var dot = Path()
            dot.addEllipse(in: CGRect(x: 4.4, y: 16.4, width: 3.2, height: 3.2))
            return [IconPart(arcs, lineWidth: 1.9), IconPart(dot, filled: true)]

        case .reader:
            // 「作者聚合阅读器」：两张叠在一起的卡片 + 卡片里的两行文字。
            // 比 RSS 的弧线更能表达「多人作品汇总到一处」。
            var back = Path()
            back.addRoundedRect(in: CGRect(x: 8.2, y: 3.6, width: 12.2, height: 10.4),
                                cornerSize: CGSize(width: 2.2, height: 2.2))
            var front = Path()
            front.addRoundedRect(in: CGRect(x: 3.6, y: 9.4, width: 13.6, height: 11.0),
                                 cornerSize: CGSize(width: 2.4, height: 2.4))
            var lines = Path()
            lines.move(to: CGPoint(x: 6.6, y: 13.4))
            lines.addLine(to: CGPoint(x: 14.2, y: 13.4))
            lines.move(to: CGPoint(x: 6.6, y: 16.6))
            lines.addLine(to: CGPoint(x: 11.8, y: 16.6))
            return [IconPart(back, lineWidth: 1.7),
                    IconPart(front, lineWidth: 1.7),
                    IconPart(lines, lineWidth: 1.5)]

        case .coolapk:
            // 酷安：圆角方块里一个开口朝右的「C」。
            var box = Path()
            box.addRoundedRect(in: CGRect(x: 3.4, y: 3.4, width: 17.2, height: 17.2),
                               cornerSize: CGSize(width: 5.0, height: 5.0))
            var c = Path()
            c.move(to: CGPoint(x: 15.6, y: 9.0))
            c.addQuadCurve(to: CGPoint(x: 12.0, y: 7.5), control: CGPoint(x: 13.9, y: 7.3))
            c.addQuadCurve(to: CGPoint(x: 7.3, y: 12.0), control: CGPoint(x: 7.6, y: 7.4))
            c.addQuadCurve(to: CGPoint(x: 12.0, y: 16.5), control: CGPoint(x: 7.6, y: 16.6))
            c.addQuadCurve(to: CGPoint(x: 15.6, y: 15.0), control: CGPoint(x: 13.9, y: 16.7))
            return [IconPart(box, lineWidth: 1.6), IconPart(c, lineWidth: 2.0)]

        case .cpu:
            var chip = Path()
            chip.addRoundedRect(in: CGRect(x: 6.6, y: 6.6, width: 10.8, height: 10.8),
                                cornerSize: CGSize(width: 2.4, height: 2.4))
            var core = Path()
            core.addRoundedRect(in: CGRect(x: 10.0, y: 10.0, width: 4.0, height: 4.0),
                                cornerSize: CGSize(width: 1.0, height: 1.0))
            var pins = Path()
            for i in 0..<3 {
                let o = 8.8 + Double(i) * 3.2
                pins.move(to: CGPoint(x: o, y: 6.6)); pins.addLine(to: CGPoint(x: o, y: 3.4))
                pins.move(to: CGPoint(x: o, y: 17.4)); pins.addLine(to: CGPoint(x: o, y: 20.6))
                pins.move(to: CGPoint(x: 6.6, y: o)); pins.addLine(to: CGPoint(x: 3.4, y: o))
                pins.move(to: CGPoint(x: 17.4, y: o)); pins.addLine(to: CGPoint(x: 20.6, y: o))
            }
            return [IconPart(chip, lineWidth: 1.7), IconPart(core, lineWidth: 1.5), IconPart(pins, lineWidth: 1.5)]

        case .book:
            var spine = Path()
            spine.move(to: CGPoint(x: 12, y: 6.4))
            spine.addLine(to: CGPoint(x: 12, y: 19.4))
            var left = Path()
            left.move(to: CGPoint(x: 12, y: 6.4))
            left.addCurve(to: CGPoint(x: 3.4, y: 5.2),
                          control1: CGPoint(x: 9.2, y: 6.4), control2: CGPoint(x: 6.0, y: 4.6))
            left.addLine(to: CGPoint(x: 3.4, y: 18.2))
            left.addCurve(to: CGPoint(x: 12, y: 19.4),
                          control1: CGPoint(x: 6.0, y: 17.6), control2: CGPoint(x: 9.2, y: 19.4))
            var right = Path()
            right.move(to: CGPoint(x: 12, y: 6.4))
            right.addCurve(to: CGPoint(x: 20.6, y: 5.2),
                           control1: CGPoint(x: 14.8, y: 6.4), control2: CGPoint(x: 18.0, y: 4.6))
            right.addLine(to: CGPoint(x: 20.6, y: 18.2))
            right.addCurve(to: CGPoint(x: 12, y: 19.4),
                           control1: CGPoint(x: 18.0, y: 17.6), control2: CGPoint(x: 14.8, y: 19.4))
            return [IconPart(left, lineWidth: 1.7), IconPart(right, lineWidth: 1.7), IconPart(spine, lineWidth: 1.5)]

        case .upArrow:
            var p = Path()
            p.move(to: CGPoint(x: 6.4, y: 14.4))
            p.addLine(to: CGPoint(x: 12, y: 8.8))
            p.addLine(to: CGPoint(x: 17.6, y: 14.4))
            return [IconPart(p, lineWidth: 2.0)]

        case .downArrow:
            var p = Path()
            p.move(to: CGPoint(x: 6.4, y: 9.6))
            p.addLine(to: CGPoint(x: 12, y: 15.2))
            p.addLine(to: CGPoint(x: 17.6, y: 9.6))
            return [IconPart(p, lineWidth: 2.0)]

        case .archive:
            var box = Path()
            box.move(to: CGPoint(x: 4.2, y: 9.4))
            box.addLine(to: CGPoint(x: 4.2, y: 19.4))
            box.addLine(to: CGPoint(x: 19.8, y: 19.4))
            box.addLine(to: CGPoint(x: 19.8, y: 9.4))
            var lid = Path()
            lid.addRoundedRect(in: CGRect(x: 3.0, y: 4.6, width: 18.0, height: 5.0),
                               cornerSize: CGSize(width: 1.8, height: 1.8))
            var slot = Path()
            slot.move(to: CGPoint(x: 9.6, y: 12.6)); slot.addLine(to: CGPoint(x: 14.4, y: 12.6))
            return [IconPart(lid, lineWidth: 1.7), IconPart(box, lineWidth: 1.7), IconPart(slot, lineWidth: 1.6)]

        case .external:
            var box = Path()
            box.move(to: CGPoint(x: 13.6, y: 4.6))
            box.addLine(to: CGPoint(x: 5.2, y: 4.6))
            box.addLine(to: CGPoint(x: 5.2, y: 18.8))
            box.addLine(to: CGPoint(x: 19.4, y: 18.8))
            box.addLine(to: CGPoint(x: 19.4, y: 10.6))
            var arrow = Path()
            arrow.move(to: CGPoint(x: 12.2, y: 11.8))
            arrow.addLine(to: CGPoint(x: 19.6, y: 4.4))
            arrow.move(to: CGPoint(x: 14.6, y: 4.4))
            arrow.addLine(to: CGPoint(x: 19.6, y: 4.4))
            arrow.addLine(to: CGPoint(x: 19.6, y: 9.4))
            return [IconPart(box, lineWidth: 1.7), IconPart(arrow, lineWidth: 1.8)]

        case .drag:
            var dots = Path()
            for row in 0..<3 {
                for col in 0..<2 {
                    dots.addEllipse(in: CGRect(x: 8.6 + Double(col) * 4.2,
                                               y: 7.4 + Double(row) * 4.2,
                                               width: 2.2, height: 2.2))
                }
            }
            return [IconPart(dots, filled: true)]

        case .todo:
            var box = Path()
            box.addRoundedRect(in: CGRect(x: 3.0, y: 4.0, width: 7.0, height: 7.0), cornerSize: CGSize(width: 2, height: 2))
            var tick = Path()
            tick.move(to: CGPoint(x: 4.6, y: 7.6)); tick.addLine(to: CGPoint(x: 6.2, y: 9.4)); tick.addLine(to: CGPoint(x: 8.6, y: 5.8))
            var lines = Path()
            lines.move(to: CGPoint(x: 13.0, y: 7.4)); lines.addLine(to: CGPoint(x: 21.0, y: 7.4))
            lines.move(to: CGPoint(x: 13.0, y: 16.6)); lines.addLine(to: CGPoint(x: 21.0, y: 16.6))
            var box2 = Path()
            box2.addRoundedRect(in: CGRect(x: 3.0, y: 13.1, width: 7.0, height: 7.0), cornerSize: CGSize(width: 2, height: 2))
            return [IconPart(box), IconPart(tick), IconPart(box2), IconPart(lines)]

        case .weather:
            var sun = Path()
            sun.addEllipse(in: CGRect(x: 8.4, y: 8.4, width: 7.2, height: 7.2))
            var rays = Path()
            for i in 0..<8 {
                let a = Double(i) * .pi / 4
                rays.move(to: CGPoint(x: 12 + cos(a) * 6.1, y: 12 + sin(a) * 6.1))
                rays.addLine(to: CGPoint(x: 12 + cos(a) * 9.4, y: 12 + sin(a) * 9.4))
            }
            return [IconPart(rays, lineWidth: 1.7), IconPart(sun)]

        case .almanac:
            var p = Path()
            p.addRoundedRect(in: CGRect(x: 3.2, y: 5.0, width: 17.6, height: 15.6), cornerSize: CGSize(width: 3, height: 3))
            p.move(to: CGPoint(x: 3.2, y: 9.6)); p.addLine(to: CGPoint(x: 20.8, y: 9.6))
            p.move(to: CGPoint(x: 8.0, y: 2.8)); p.addLine(to: CGPoint(x: 8.0, y: 6.8))
            p.move(to: CGPoint(x: 16.0, y: 2.8)); p.addLine(to: CGPoint(x: 16.0, y: 6.8))
            return [IconPart(p)]

        case .transfer:
            var tray = Path()
            tray.move(to: CGPoint(x: 3.4, y: 14.6))
            tray.addLine(to: CGPoint(x: 3.4, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 14.6))
            var arrow = Path()
            arrow.move(to: CGPoint(x: 12, y: 16.4)); arrow.addLine(to: CGPoint(x: 12, y: 4.2))
            arrow.move(to: CGPoint(x: 7.4, y: 8.8)); arrow.addLine(to: CGPoint(x: 12, y: 4.2))
            arrow.addLine(to: CGPoint(x: 16.6, y: 8.8))
            return [IconPart(tray), IconPart(arrow)]

        case .backup:
            var tray = Path()
            tray.move(to: CGPoint(x: 3.4, y: 14.6))
            tray.addLine(to: CGPoint(x: 3.4, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 14.6))
            var arrow = Path()
            arrow.move(to: CGPoint(x: 12, y: 4.2)); arrow.addLine(to: CGPoint(x: 12, y: 15.6))
            arrow.move(to: CGPoint(x: 7.4, y: 11.2)); arrow.addLine(to: CGPoint(x: 12, y: 15.6))
            arrow.addLine(to: CGPoint(x: 16.6, y: 11.2))
            return [IconPart(tray), IconPart(arrow)]

        case .device:
            var p = Path()
            p.addRoundedRect(in: CGRect(x: 3.4, y: 5.2, width: 17.2, height: 11.4), cornerSize: CGSize(width: 2.4, height: 2.4))
            p.move(to: CGPoint(x: 1.8, y: 19.0)); p.addLine(to: CGPoint(x: 22.2, y: 19.0))
            return [IconPart(p)]
        case .group:
            var p = Path()
            p.addRoundedRect(in: CGRect(x: 2.2, y: 4.6, width: 12.4, height: 9.8), cornerSize: CGSize(width: 3.4, height: 3.4))
            p.addRoundedRect(in: CGRect(x: 9.6, y: 10.2, width: 12.2, height: 9.4), cornerSize: CGSize(width: 3.4, height: 3.4))
            return [IconPart(p)]

        case .back:
            var p = Path()
            p.move(to: CGPoint(x: 14.6, y: 4.6))
            p.addLine(to: CGPoint(x: 7.4, y: 12))
            p.addLine(to: CGPoint(x: 14.6, y: 19.4))
            return [IconPart(p, lineWidth: 2.1)]

        case .chevron:
            var p = Path()
            p.move(to: CGPoint(x: 9.4, y: 5.2))
            p.addLine(to: CGPoint(x: 16.4, y: 12))
            p.addLine(to: CGPoint(x: 9.4, y: 18.8))
            return [IconPart(p, lineWidth: 1.8)]

        case .chevronDown:
            var p = Path()
            p.move(to: CGPoint(x: 5.2, y: 9.4))
            p.addLine(to: CGPoint(x: 12, y: 16.4))
            p.addLine(to: CGPoint(x: 18.8, y: 9.4))
            return [IconPart(p, lineWidth: 1.8)]

        case .check:
            var p = Path()
            p.move(to: CGPoint(x: 4.6, y: 12.4))
            p.addLine(to: CGPoint(x: 9.8, y: 17.6))
            p.addLine(to: CGPoint(x: 19.4, y: 6.8))
            return [IconPart(p, lineWidth: 2.1)]

        case .close:
            var p = Path()
            p.move(to: CGPoint(x: 5.4, y: 5.4)); p.addLine(to: CGPoint(x: 18.6, y: 18.6))
            p.move(to: CGPoint(x: 18.6, y: 5.4)); p.addLine(to: CGPoint(x: 5.4, y: 18.6))
            return [IconPart(p, lineWidth: 1.9)]

        case .folder:
            var p = Path()
            p.move(to: CGPoint(x: 3.0, y: 7.6))
            p.addLine(to: CGPoint(x: 8.8, y: 7.6))
            p.addLine(to: CGPoint(x: 10.8, y: 9.8))
            p.addLine(to: CGPoint(x: 21.0, y: 9.8))
            p.addLine(to: CGPoint(x: 21.0, y: 19.0))
            p.addLine(to: CGPoint(x: 3.0, y: 19.0))
            p.closeSubpath()
            return [IconPart(p)]

        case .circle:
            var p = Path()
            p.addEllipse(in: CGRect(x: 5, y: 5, width: 14, height: 14))
            return [IconPart(p, lineWidth: 1.8)]

        case .shield:
            var p = Path()
            p.move(to: CGPoint(x: 12, y: 3.2))
            p.addLine(to: CGPoint(x: 20.2, y: 6.2))
            p.addLine(to: CGPoint(x: 18.6, y: 14.6))
            p.addCurve(to: CGPoint(x: 12, y: 20.8),
                       control1: CGPoint(x: 17.6, y: 18.4), control2: CGPoint(x: 14.4, y: 20.8))
            p.addCurve(to: CGPoint(x: 5.4, y: 14.6),
                       control1: CGPoint(x: 9.6, y: 20.8), control2: CGPoint(x: 6.4, y: 18.4))
            p.addLine(to: CGPoint(x: 3.8, y: 6.2))
            p.closeSubpath()
            return [IconPart(p)]

        case .smile:
            var face = Path()
            face.addEllipse(in: CGRect(x: 3.0, y: 3.0, width: 18, height: 18))
            var eyes = Path()
            eyes.addEllipse(in: CGRect(x: 8.2, y: 8.4, width: 2.2, height: 2.2))
            eyes.addEllipse(in: CGRect(x: 13.6, y: 8.4, width: 2.2, height: 2.2))
            var mouth = Path()
            mouth.move(to: CGPoint(x: 7.8, y: 13.6))
            mouth.addQuadCurve(to: CGPoint(x: 16.2, y: 13.6), control: CGPoint(x: 12.0, y: 18.4))
            return [IconPart(face), IconPart(eyes, filled: true), IconPart(mouth)]

        case .trash:
            var lid = Path()
            lid.move(to: CGPoint(x: 3.6, y: 6.4)); lid.addLine(to: CGPoint(x: 20.4, y: 6.4))
            lid.move(to: CGPoint(x: 9.4, y: 6.4)); lid.addLine(to: CGPoint(x: 9.8, y: 3.2))
            lid.addLine(to: CGPoint(x: 14.2, y: 3.2)); lid.addLine(to: CGPoint(x: 14.6, y: 6.4))
            var can = Path()
            can.move(to: CGPoint(x: 5.6, y: 6.4))
            can.addLine(to: CGPoint(x: 6.8, y: 20.4))
            can.addLine(to: CGPoint(x: 17.2, y: 20.4))
            can.addLine(to: CGPoint(x: 18.4, y: 6.4))
            var ribs = Path()
            ribs.move(to: CGPoint(x: 10.2, y: 10.2)); ribs.addLine(to: CGPoint(x: 10.6, y: 17.2))
            ribs.move(to: CGPoint(x: 13.8, y: 10.2)); ribs.addLine(to: CGPoint(x: 13.4, y: 17.2))
            return [IconPart(lid), IconPart(can), IconPart(ribs, lineWidth: 1.6)]

        case .refresh:
            var p = Path()
            p.addArc(center: CGPoint(x: 12, y: 12), radius: 7.6,
                     startAngle: .degrees(-50), endAngle: .degrees(210), clockwise: false)
            p.move(to: CGPoint(x: 18.4, y: 3.6))
            p.addLine(to: CGPoint(x: 19.2, y: 9.0))
            p.addLine(to: CGPoint(x: 13.9, y: 8.0))
            return [IconPart(p, lineWidth: 1.9)]

        case .wifi:
            var p = Path()
            p.addArc(center: CGPoint(x: 12, y: 18.6), radius: 9.4,
                     startAngle: .degrees(205), endAngle: .degrees(335), clockwise: false)
            p.addArc(center: CGPoint(x: 12, y: 18.6), radius: 5.8,
                     startAngle: .degrees(205), endAngle: .degrees(335), clockwise: false)
            var dot = Path()
            dot.addEllipse(in: CGRect(x: 10.6, y: 17.0, width: 2.8, height: 2.8))
            return [IconPart(p, lineWidth: 1.8), IconPart(dot, filled: true)]

        case .sparkles:
            var big = Path()
            big.move(to: CGPoint(x: 11.4, y: 3.0))
            big.addCurve(to: CGPoint(x: 19.0, y: 10.6),
                         control1: CGPoint(x: 12.4, y: 5.2), control2: CGPoint(x: 16.8, y: 9.6))
            big.addCurve(to: CGPoint(x: 11.4, y: 18.2),
                         control1: CGPoint(x: 16.8, y: 11.6), control2: CGPoint(x: 12.4, y: 16.0))
            big.addCurve(to: CGPoint(x: 3.8, y: 10.6),
                         control1: CGPoint(x: 10.4, y: 16.0), control2: CGPoint(x: 6.0, y: 11.6))
            big.addCurve(to: CGPoint(x: 11.4, y: 3.0),
                         control1: CGPoint(x: 6.0, y: 9.6), control2: CGPoint(x: 10.4, y: 5.2))
            big.closeSubpath()
            var small = Path()
            small.move(to: CGPoint(x: 18.4, y: 15.2))
            small.addCurve(to: CGPoint(x: 21.4, y: 18.2),
                           control1: CGPoint(x: 19.0, y: 16.4), control2: CGPoint(x: 20.2, y: 17.6))
            small.addCurve(to: CGPoint(x: 18.4, y: 21.2),
                           control1: CGPoint(x: 20.2, y: 18.8), control2: CGPoint(x: 19.0, y: 20.0))
            small.addCurve(to: CGPoint(x: 15.4, y: 18.2),
                           control1: CGPoint(x: 17.8, y: 20.0), control2: CGPoint(x: 16.6, y: 18.8))
            small.addCurve(to: CGPoint(x: 18.4, y: 15.2),
                           control1: CGPoint(x: 16.6, y: 17.6), control2: CGPoint(x: 17.8, y: 16.4))
            small.closeSubpath()
            return [IconPart(big, filled: true), IconPart(small, filled: true)]

        case .logo:
            // 工作台标记：对话气泡 + 内部四宫格，代表「中枢 + 四类工具」。
            var bubble = Path()
            bubble.addRoundedRect(in: CGRect(x: 2.6, y: 3.4, width: 18.8, height: 13.6),
                                  cornerSize: CGSize(width: 5.2, height: 5.2))
            bubble.move(to: CGPoint(x: 8.4, y: 16.6))
            bubble.addLine(to: CGPoint(x: 7.0, y: 20.8))
            bubble.addLine(to: CGPoint(x: 12.8, y: 16.6))
            bubble.closeSubpath()
            var dots = Path()
            dots.addRoundedRect(in: CGRect(x: 6.9, y: 7.1, width: 3.4, height: 3.4), cornerSize: CGSize(width: 1.1, height: 1.1))
            dots.addRoundedRect(in: CGRect(x: 11.7, y: 7.1, width: 3.4, height: 3.4), cornerSize: CGSize(width: 1.1, height: 1.1))
            dots.addRoundedRect(in: CGRect(x: 6.9, y: 11.5, width: 3.4, height: 3.4), cornerSize: CGSize(width: 1.1, height: 1.1))
            dots.addRoundedRect(in: CGRect(x: 11.7, y: 11.5, width: 3.4, height: 3.4), cornerSize: CGSize(width: 1.1, height: 1.1))
            return [IconPart(bubble, lineWidth: 1.9), IconPart(dots, filled: true)]

        case .photo:
            var frame = Path()
            frame.addRoundedRect(in: CGRect(x: 3.0, y: 4.8, width: 18.0, height: 14.4),
                                 cornerSize: CGSize(width: 3.2, height: 3.2))
            var sun = Path()
            sun.addEllipse(in: CGRect(x: 6.4, y: 7.6, width: 3.4, height: 3.4))
            var hill = Path()
            hill.move(to: CGPoint(x: 4.6, y: 18.0))
            hill.addLine(to: CGPoint(x: 9.8, y: 12.6))
            hill.addLine(to: CGPoint(x: 13.2, y: 15.9))
            hill.addLine(to: CGPoint(x: 15.9, y: 13.1))
            hill.addLine(to: CGPoint(x: 19.4, y: 18.0))
            return [IconPart(frame), IconPart(sun), IconPart(hill, lineWidth: 1.6)]

        case .lock:
            var body = Path()
            body.addRoundedRect(in: CGRect(x: 4.8, y: 10.4, width: 14.4, height: 10.0),
                                cornerSize: CGSize(width: 3.0, height: 3.0))
            var shackle = Path()
            shackle.addArc(center: CGPoint(x: 12, y: 10.4), radius: 4.3,
                           startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            return [IconPart(body), IconPart(shackle, lineWidth: 1.8)]

        case .bell:
            var bell = Path()
            bell.move(to: CGPoint(x: 6.2, y: 16.2))
            bell.addCurve(to: CGPoint(x: 7.4, y: 8.8),
                          control1: CGPoint(x: 6.4, y: 13.8), control2: CGPoint(x: 6.4, y: 10.4))
            bell.addCurve(to: CGPoint(x: 16.6, y: 8.8),
                          control1: CGPoint(x: 8.6, y: 6.2), control2: CGPoint(x: 15.4, y: 6.2))
            bell.addCurve(to: CGPoint(x: 17.8, y: 16.2),
                          control1: CGPoint(x: 17.6, y: 10.4), control2: CGPoint(x: 17.6, y: 13.8))
            bell.closeSubpath()
            var clapper = Path()
            clapper.move(to: CGPoint(x: 10.2, y: 17.6))
            clapper.addQuadCurve(to: CGPoint(x: 13.8, y: 17.6), control: CGPoint(x: 12.0, y: 20.4))
            return [IconPart(bell), IconPart(clapper, lineWidth: 1.7)]

        case .memo:
            var p = Path()
            p.move(to: CGPoint(x: 4.8, y: 3.8))
            p.addLine(to: CGPoint(x: 15.2, y: 3.8))
            p.addLine(to: CGPoint(x: 19.4, y: 8.0))
            p.addLine(to: CGPoint(x: 19.4, y: 20.2))
            p.addLine(to: CGPoint(x: 4.8, y: 20.2))
            p.closeSubpath()
            p.move(to: CGPoint(x: 15.2, y: 3.8))
            p.addLine(to: CGPoint(x: 15.2, y: 8.0))
            p.addLine(to: CGPoint(x: 19.4, y: 8.0))
            var lines = Path()
            lines.move(to: CGPoint(x: 8.0, y: 10.4)); lines.addLine(to: CGPoint(x: 16.2, y: 10.4))
            lines.move(to: CGPoint(x: 8.0, y: 14.0)); lines.addLine(to: CGPoint(x: 16.2, y: 14.0))
            lines.move(to: CGPoint(x: 8.0, y: 17.6)); lines.addLine(to: CGPoint(x: 13.0, y: 17.6))
            return [IconPart(p), IconPart(lines, lineWidth: 1.6)]

        case .list:
            var rows = Path()
            rows.move(to: CGPoint(x: 8.0, y: 7.2)); rows.addLine(to: CGPoint(x: 20.0, y: 7.2))
            rows.move(to: CGPoint(x: 8.0, y: 12.0)); rows.addLine(to: CGPoint(x: 20.0, y: 12.0))
            rows.move(to: CGPoint(x: 8.0, y: 16.8)); rows.addLine(to: CGPoint(x: 20.0, y: 16.8))
            var dots = Path()
            dots.addEllipse(in: CGRect(x: 3.8, y: 6.1, width: 2.2, height: 2.2))
            dots.addEllipse(in: CGRect(x: 3.8, y: 10.9, width: 2.2, height: 2.2))
            dots.addEllipse(in: CGRect(x: 3.8, y: 15.7, width: 2.2, height: 2.2))
            return [IconPart(rows, lineWidth: 1.8), IconPart(dots, filled: true)]

        case .download:
            var tray = Path()
            tray.move(to: CGPoint(x: 3.4, y: 14.8))
            tray.addLine(to: CGPoint(x: 3.4, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 19.2))
            tray.addLine(to: CGPoint(x: 20.6, y: 14.8))
            var arrow = Path()
            arrow.move(to: CGPoint(x: 12, y: 4.4)); arrow.addLine(to: CGPoint(x: 12, y: 15.2))
            arrow.move(to: CGPoint(x: 7.6, y: 10.9)); arrow.addLine(to: CGPoint(x: 12, y: 15.2))
            arrow.addLine(to: CGPoint(x: 16.4, y: 10.9))
            return [IconPart(tray), IconPart(arrow)]

        case .play:
            var ring = Path()
            ring.addEllipse(in: CGRect(x: 3.2, y: 3.2, width: 17.6, height: 17.6))
            var tri = Path()
            tri.move(to: CGPoint(x: 9.8, y: 7.6))
            tri.addLine(to: CGPoint(x: 16.6, y: 12))
            tri.addLine(to: CGPoint(x: 9.8, y: 16.4))
            tri.closeSubpath()
            return [IconPart(ring), IconPart(tri, filled: true)]

        case .music:
            var head = Path()
            head.addEllipse(in: CGRect(x: 3.6, y: 15.0, width: 5.4, height: 4.6))
            head.addEllipse(in: CGRect(x: 13.4, y: 13.2, width: 5.4, height: 4.6))
            var stem = Path()
            stem.move(to: CGPoint(x: 9.0, y: 17.2))
            stem.addLine(to: CGPoint(x: 9.0, y: 6.0))
            stem.addLine(to: CGPoint(x: 18.8, y: 4.2))
            stem.addLine(to: CGPoint(x: 18.8, y: 15.4))
            return [IconPart(head, filled: true), IconPart(stem, lineWidth: 1.7)]

        case .copy:
            var back = Path()
            back.addRoundedRect(in: CGRect(x: 3.0, y: 3.0, width: 12.0, height: 12.0),
                                cornerSize: CGSize(width: 2.6, height: 2.6))
            var front = Path()
            front.addRoundedRect(in: CGRect(x: 8.4, y: 8.4, width: 12.0, height: 12.0),
                                 cornerSize: CGSize(width: 2.6, height: 2.6))
            return [IconPart(back, lineWidth: 1.7), IconPart(front, lineWidth: 1.7)]

        case .info:
            var ring = Path()
            ring.addEllipse(in: CGRect(x: 3.2, y: 3.2, width: 17.6, height: 17.6))
            var dot = Path()
            dot.addEllipse(in: CGRect(x: 10.9, y: 7.4, width: 2.2, height: 2.2))
            var stem = Path()
            stem.move(to: CGPoint(x: 12, y: 11.2))
            stem.addLine(to: CGPoint(x: 12, y: 16.6))
            return [IconPart(ring, lineWidth: 1.7), IconPart(dot, filled: true), IconPart(stem, lineWidth: 1.9)]
        }
    }
}

/// 把 Path 包装成 Shape（避免与 SwiftUI.AnyShape 重名）。
private struct RawPathShape: Shape {
    let path: Path
    func path(in rect: CGRect) -> Path { path }
}
