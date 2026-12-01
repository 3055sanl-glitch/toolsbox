import SwiftUI

// MARK: - 待办日历

/// 待办页顶部的月历：切年/切月、点日期筛选，有未完成待办的日期标红。
///
/// 只做「看与选」，不持有数据：待办集合由外面传进来，避免两处状态打架。
struct TodoCalendar: View {
    @Binding var month: Date          // 当前显示月份（该月 1 日 00:00）
    @Binding var selected: Date?      // nil = 全部
    /// 有未完成待办的日期（已归一化到当天 00:00）→ 条数。
    let marks: [Date: Int]

    @Environment(\.colorScheme) private var scheme
    @State private var pickingMonth = false

    private let cal = Calendar.current
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    var body: some View {
        VStack(spacing: 8) {
            header
            weekdayRow
            grid
            footer
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .card(padding: 0)
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 6) {
            Button { shift(by: -1) } label: {
                Icon.back.body(size: 10)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("上一月")

            Button { pickingMonth.toggle() } label: {
                HStack(spacing: 4) {
                    Text(monthTitle).font(.system(size: 12.5, weight: .semibold))
                    Icon.chevronDown.body(size: 9).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $pickingMonth, arrowEdge: .bottom) {
                MonthPicker(month: $month) { pickingMonth = false }
            }

            Button { shift(by: 1) } label: {
                Icon.chevron.body(size: 10)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("下一月")

            Spacer()

            if selected != nil {
                Button {
                    withAnimation(Motion.soft) { selected = nil }
                } label: {
                    Text("全部")
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.06)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("取消日期筛选")
            }

            Button {
                withAnimation(Motion.soft) {
                    month = startOfMonth(Date())
                    selected = cal.startOfDay(for: Date())
                }
            } label: {
                Text("今天")
                    .font(.system(size: 10.5))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Palette.accent.opacity(0.12)))
                    .foregroundStyle(Palette.accent)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var weekdayRow: some View {
        HStack(spacing: 0) {
            ForEach(weekdays, id: \.self) { w in
                Text(w)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: 日期格

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                if let day {
                    dayCell(day)
                } else {
                    Color.clear.frame(height: 30)
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let isSelected = selected.map { cal.isDate($0, inSameDayAs: day) } ?? false
        let isToday = cal.isDateInToday(day)
        let count = marks[cal.startOfDay(for: day)] ?? 0
        let isWeekend = cal.isDateInWeekend(day)

        return Button {
            withAnimation(Motion.soft) {
                selected = isSelected ? nil : cal.startOfDay(for: day)
            }
        } label: {
            VStack(spacing: 2) {
                Text(dayNumber(day))
                    .font(.system(size: 11.5, weight: isToday || count > 0 ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white
                                     : (count > 0 ? Palette.danger : (isWeekend ? Color.secondary : Color.primary)))
                    .monospacedDigit()

                Circle()
                    .fill(isSelected ? Color.white.opacity(0.9) : Palette.danger)
                    .frame(width: 3.5, height: 3.5)
                    .opacity(count > 0 ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Palette.accent
                          : (count > 0 ? Palette.danger.opacity(0.09) : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isToday && !isSelected ? Palette.accent.opacity(0.55) : Color.clear,
                            lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(count > 0 ? "\(dayNumber(day)) 日 · \(count) 项待办" : "\(dayNumber(day)) 日")
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 6) {
            if let s = selected {
                Text(selectedText(s))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else {
                Text("本月 \(monthMarkCount) 项待办 · 点日期筛选")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            HStack(spacing: 3) {
                Circle().fill(Palette.danger).frame(width: 4, height: 4)
                Text("有待办").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
        }
        .padding(.top, 2)
    }

    // MARK: 计算

    private var monthTitle: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年 M月"
        return f.string(from: month)
    }

    private var monthMarkCount: Int {
        let range = cal.range(of: .day, in: .month, for: month) ?? 1..<2
        let first = startOfMonth(month)
        return range.compactMap { cal.date(byAdding: .day, value: $0 - 1, to: first) }
            .reduce(0) { $0 + (marks[cal.startOfDay(for: $1)] ?? 0) }
    }

    private func selectedText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return "只看 " + f.string(from: d)
    }

    private func dayNumber(_ d: Date) -> String {
        "\(cal.component(.day, from: d))"
    }

    private func startOfMonth(_ d: Date) -> Date {
        cal.date(from: cal.dateComponents([.year, .month], from: d)) ?? d
    }

    /// 前面补空位把 1 号对齐到周一开始，末尾补到整周。
    private var cells: [Date?] {
        let first = startOfMonth(month)
        // Calendar 的 weekday：周日=1 … 周六=7；这里按周一起排。
        let weekday = cal.component(.weekday, from: first)
        let leading = (weekday + 5) % 7
        let days = cal.range(of: .day, in: .month, for: first)?.count ?? 30

        var out: [Date?] = Array(repeating: nil, count: leading)
        for i in 0..<days {
            out.append(cal.date(byAdding: .day, value: i, to: first))
        }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    private func shift(by months: Int) {
        withAnimation(Motion.soft) {
            month = cal.date(byAdding: .month, value: months, to: startOfMonth(month)) ?? month
            // 切月后把选中日期清掉，避免「选中的日子不在当前月」这种怪状态。
            selected = nil
        }
    }
}

/// 年月选择弹窗：年份可加减，月份点一下即跳。
private struct MonthPicker: View {
    @Binding var month: Date
    var onDone: () -> Void
    @State private var year: Int = Calendar.current.component(.year, from: Date())

    private let cal = Calendar.current

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { year -= 1 } label: {
                    Icon.back.body(size: 10).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("\(String(year))年")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: 66)
                Button { year += 1 } label: {
                    Icon.chevron.body(size: 10).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                Button("回今天") {
                    let now = Date()
                    year = cal.component(.year, from: now)
                    month = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
                    onDone()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.accent)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(1...12, id: \.self) { m in
                    Button {
                        if let d = cal.date(from: DateComponents(year: year, month: m, day: 1)) {
                            month = d
                        }
                        onDone()
                    } label: {
                        Text("\(m)月")
                            .font(.system(size: 11.5, weight: isCurrent(m) ? .semibold : .regular))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isCurrent(m) ? Palette.accent.opacity(0.15) : Color.primary.opacity(0.05))
                            )
                            .foregroundStyle(isCurrent(m) ? Palette.accent : Color.primary)
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(width: 236)
        .onAppear { year = cal.component(.year, from: month) }
    }

    private func isCurrent(_ m: Int) -> Bool {
        cal.component(.year, from: month) == year && cal.component(.month, from: month) == m
    }
}
