import SwiftUI

/// 表情面板：分类浏览 + 最近使用，点击即在输入框光标处插入。
struct EmojiPicker: View {
    var onPick: (String) -> Void

    @State private var category: EmojiCategory = .smileys
    @AppStorage("wb-recent-emoji") private var recentsRaw: String = ""

    private var recents: [String] {
        recentsRaw.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 2), count: 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 分类切换
            HStack(spacing: 2) {
                ForEach(EmojiCategory.allCases) { c in
                    Button {
                        withAnimation(Motion.soft) { category = c }
                    } label: {
                        Text(c.badge)
                            .font(.system(size: 15))
                            .frame(width: 34, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(category == c ? Color.primary.opacity(0.1) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(c.title)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider().opacity(0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !recents.isEmpty && category == .smileys {
                        sectionTitle("最近使用")
                        grid(recents)
                    }
                    sectionTitle(category.title)
                    grid(category.items)
                }
                .padding(10)
            }.scrollIndicators(.hidden)
            .frame(height: 248)
        }
        .frame(width: 312)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.leading, 2)
    }

    private func grid(_ items: [String]) -> some View {
        LazyVGrid(columns: columns, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, e in
                Button {
                    onPick(e)
                    remember(e)
                } label: {
                    Text(e)
                        .font(.system(size: 20))
                        .frame(width: 34, height: 32)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(EmojiButtonStyle())
            }
        }
    }

    private func remember(_ e: String) {
        var list = recents
        list.removeAll { $0 == e }
        list.insert(e, at: 0)
        recentsRaw = list.prefix(24).joined(separator: " ")
    }
}

/// 悬停才给底色，避免面板满是方块。
private struct EmojiButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? Color.primary.opacity(0.18) : Color.clear)
            )
    }
}

// MARK: - 分类

enum EmojiCategory: String, CaseIterable, Identifiable {
    case smileys, gestures, animals, food, activity, symbols

    var id: String { rawValue }

    var badge: String {
        switch self {
        case .smileys: return "😀"
        case .gestures: return "👍"
        case .animals: return "🐼"
        case .food: return "🍜"
        case .activity: return "⚽️"
        case .symbols: return "💡"
        }
    }

    var title: String {
        switch self {
        case .smileys: return "表情"
        case .gestures: return "手势"
        case .animals: return "动物"
        case .food: return "食物"
        case .activity: return "活动"
        case .symbols: return "符号"
        }
    }

    var items: [String] {
        switch self {
        case .smileys:
            return ["😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂", "🙂", "🙃", "😉", "😊",
                    "😇", "🥰", "😍", "🤩", "😘", "😗", "😚", "😙", "🥲", "😋", "😛", "😜",
                    "🤪", "😝", "🤑", "🤗", "🤭", "🤫", "🤔", "🤐", "🤨", "😐", "😑", "😶",
                    "😏", "😒", "🙄", "😬", "🤥", "😌", "😔", "😪", "🤤", "😴", "😷", "🤒",
                    "🤕", "🤢", "🤮", "🥵", "🥶", "😵", "🤯", "🤠", "🥳", "😎", "🤓", "🧐",
                    "😕", "😟", "🙁", "😮", "😯", "😲", "😳", "🥺", "😦", "😧", "😨", "😰",
                    "😥", "😢", "😭", "😱", "😖", "😣", "😞", "😓", "😩", "😫", "🥱", "😤",
                    "😡", "😠", "🤬", "😈", "👿", "💀", "☠️", "💩", "🤡", "👻", "👽", "🤖"]
        case .gestures:
            return ["👍", "👎", "👌", "🤌", "🤏", "✌️", "🤞", "🤟", "🤘", "🤙", "👈", "👉",
                    "👆", "👇", "☝️", "👋", "🤚", "🖐️", "✋", "🖖", "👏", "🙌", "🤝", "🙏",
                    "✍️", "💅", "🤳", "💪", "🦾", "🫶", "👀", "🧠", "🫀", "👶", "🧑", "👨",
                    "👩", "🧓", "👮", "🕵️", "💂", "👷", "🧑‍💻", "🧑‍🍳", "🧑‍🎨", "🧑‍🚀", "🦸", "🧙"]
        case .animals:
            return ["🐶", "🐱", "🐭", "🐹", "🐰", "🦊", "🐻", "🐼", "🐨", "🐯", "🦁", "🐮",
                    "🐷", "🐸", "🐵", "🙈", "🙉", "🙊", "🐔", "🐧", "🐦", "🐤", "🦆", "🦅",
                    "🦉", "🦇", "🐺", "🐗", "🐴", "🦄", "🐝", "🐛", "🦋", "🐌", "🐞", "🐜",
                    "🐢", "🐍", "🦎", "🐙", "🦑", "🦐", "🦀", "🐡", "🐠", "🐟", "🐬", "🐳"]
        case .food:
            return ["🍎", "🍐", "🍊", "🍋", "🍌", "🍉", "🍇", "🍓", "🫐", "🍒", "🍑", "🥭",
                    "🍍", "🥥", "🥝", "🍅", "🍆", "🥑", "🥦", "🥬", "🥒", "🌶️", "🌽", "🥕",
                    "🍞", "🥐", "🥖", "🧀", "🥚", "🍳", "🥞", "🍔", "🍟", "🍕", "🌭", "🥪",
                    "🌮", "🌯", "🍜", "🍲", "🍛", "🍣", "🍤", "🍚", "🥟", "🍡", "🍰", "🍵"]
        case .activity:
            return ["⚽️", "🏀", "🏈", "⚾️", "🎾", "🏐", "🏉", "🎱", "🏓", "🏸", "🥊", "🥋",
                    "⛳️", "🏹", "🎣", "🤿", "🎽", "🛹", "🛼", "🎿", "⛸️", "🥌", "🎯", "🎮",
                    "🕹️", "🎲", "🧩", "🎨", "🎬", "🎤", "🎧", "🎼", "🎹", "🥁", "🎺", "🎸",
                    "🏆", "🥇", "🥈", "🥉", "🎖️", "🎫", "🎪", "🎭", "🎉", "🎊", "🎈", "🎁"]
        case .symbols:
            return ["❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "💔", "❣️", "💕", "💞",
                    "💓", "💗", "💖", "💘", "💝", "✨", "⭐️", "🌟", "💫", "⚡️", "🔥", "💥",
                    "✅", "❌", "❗️", "❓", "💯", "🔔", "📌", "📎", "🔗", "🔒", "🔑", "🛠️",
                    "💻", "🖥️", "⌨️", "🖱️", "📱", "📟", "☁️", "🌙", "☀️", "🌈", "🎵", "🎶"]
        }
    }
}
