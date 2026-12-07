import KokoroCore
import SwiftUI

struct ReactionFlowLayout: Layout {
    typealias AnimatableData = EmptyAnimatableData

    var spacing: CGFloat = 6

    private struct Item {
        let position: CGPoint
        let size: CGSize
    }

    private struct Arrangement {
        let items: [Item]
        let size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let arranged = arrangement(for: subviews, maxWidth: proposal.width ?? .infinity)
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            width = arranged.size.width
        }
        return CGSize(width: width, height: arranged.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrangement(for: subviews, maxWidth: bounds.width)
        for (subview, item) in zip(subviews, arranged.items) {
            subview.place(
                at: CGPoint(x: bounds.minX + item.position.x, y: bounds.minY + item.position.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
            )
        }
    }

    private func arrangement(for subviews: Subviews, maxWidth: CGFloat) -> Arrangement {
        var items: [Item] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }

            let position = CGPoint(x: x, y: y)
            items.append(Item(position: position, size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, position.x + size.width)
        }

        return Arrangement(items: items, size: CGSize(width: maxX, height: items.isEmpty ? 0 : y + rowHeight))
    }
}

struct ReactionAddIcon: View {
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: "face.smiling")
            .font(.system(size: size))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "plus")
                    .font(.system(size: size * 0.5, weight: .bold))
                    .offset(x: size * 0.15, y: size * 0.1)
            }
            .accessibilityHidden(true)
    }
}

struct MessageReactionsView: View {
    let message: Message
    let currentProfileID: String?
    let onToggle: (String) -> Void
    let onAdd: (String) -> Void

    @Environment(\.appFontScale) private var fontScale
    @State private var isPickerPresented = false

    private var chipHeight: CGFloat {
        max(26, 26 * fontScale)
    }

    var body: some View {
        if !message.reactions.isEmpty {
            ReactionFlowLayout(spacing: 6) {
                ForEach(message.reactions, id: \.emoji) { reaction in
                    reactionChip(reaction)
                }
                addReactionButton
            }
            .padding(.top, 6)
        }
    }

    private func reactionChip(_ reaction: MessageReaction) -> some View {
        let hasReacted = ReactionRules.hasReacted(reaction, profileID: currentProfileID)
        return Button {
            onToggle(reaction.emoji)
        } label: {
            HStack(spacing: 4) {
                Text(reaction.emoji)
                    .scaledFont(size: 15)
                Text(verbatim: "\(reaction.count)")
                    .scaledFont(size: 12, weight: .medium)
                    .foregroundStyle(hasReacted ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: chipHeight)
            .background(
                hasReacted ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(hasReacted ? Color.accentColor : Color.primary.opacity(0.12))
            )
        }
        .buttonStyle(.plain)
        .help("\(reaction.emoji) \(reaction.count)人")
        .accessibilityLabel(accessibilityLabel(for: reaction, hasReacted: hasReacted))
        .accessibilityHint("リアクションを切り替えます")
        .accessibilityAddTraits(hasReacted ? .isSelected : [])
    }

    private var addReactionButton: some View {
        Button {
            isPickerPresented = true
        } label: {
            ReactionAddIcon(size: 12)
                .foregroundStyle(.secondary)
                .frame(width: chipHeight, height: chipHeight)
                .background(Color.primary.opacity(0.06), in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .help("リアクションを追加")
        .accessibilityLabel("リアクションを追加")
        .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
            EmojiPickerView { emoji in
                isPickerPresented = false
                onAdd(emoji)
            }
        }
    }

    private func accessibilityLabel(for reaction: MessageReaction, hasReacted: Bool) -> String {
        let label = "\(reaction.emoji) リアクション \(reaction.count)件"
        return hasReacted ? label + "、自分も追加済み" : label
    }
}
