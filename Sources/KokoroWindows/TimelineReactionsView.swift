import Foundation
import KokoroCore
import UWP
import WinUI
import WindowsFoundation

/// Reaction chips under one timeline message. Chips are updated in place so
/// reaction-only changes do not close an open picker.
@MainActor
final class TimelineReactionsView {
    private let root = StackPanel()
    private let theme = WindowsTimelineTheme()
    private let onToggle: (String) -> Void
    private let onAdd: (String) -> Void
    private let currentProfileID: String?
    private var picker: WindowsEmojiPickerFlyout?
    private var events: [EventCleanup] = []
    private var retainedElements: [FrameworkElement] = []
    private var chips: [String: ReactionChipControl] = [:]
    private var addButtonControl: Button?
    private var reactionItems: [FrameworkElement] = []
    private var estimatedItemWidths: [Double] = []
    private var rowPanels: [StackPanel] = []
    private var assignedRowCounts: [Int] = []
    private var latestMessage: Message?
    private var pendingEmptyState = false
    private var disposed = false

    var element: FrameworkElement { root }
    var isPickerOpen: Bool { picker?.isOpen == true }
    var onPickerClosed: (() -> Void)?

    init(message: Message, currentProfileID: String?,
         onToggle: @escaping (String) -> Void, onAdd: @escaping (String) -> Void) {
        self.onToggle = onToggle
        self.onAdd = onAdd
        self.currentProfileID = currentProfileID
        root.spacing = 6
        root.margin = .init(left: 0, top: 6, right: 0, bottom: 0)
        root.horizontalAlignment = .stretch
        update(message: message)
        events.append(root.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, !self.disposed else { return }
            self.reflow(availableWidth: self.root.actualWidth)
        })
    }

    func applyTheme(_ value: ElementTheme) {
        theme.apply(value)
        for chip in chips.values { chip.applyTheme(value) }
        picker?.applyTheme(value)
    }

    func showPicker(anchoredTo target: FrameworkElement) {
        guard !disposed else { return }
        let picker: WindowsEmojiPickerFlyout
        if let existing = self.picker {
            picker = existing
        } else {
            let created = WindowsEmojiPickerFlyout(onSelect: onAdd)
            created.onClosed = { [weak self] in
                self?.pickerClosed()
            }
            created.applyTheme(theme.current)
            self.picker = created
            picker = created
        }
        picker.show(anchoredTo: target)
    }

    func update(message: Message) {
        guard !disposed else { return }
        latestMessage = message
        if picker?.isOpen == true {
            if message.reactions.isEmpty { pendingEmptyState = true }
            if pendingEmptyState { return }
        }
        pendingEmptyState = false
        var items: [FrameworkElement] = []
        var widths: [Double] = []
        var activeEmoji = Set<String>()
        for reaction in message.reactions {
            guard activeEmoji.insert(reaction.emoji).inserted else { continue }
            let chip: ReactionChipControl
            if let existing = chips[reaction.emoji] {
                existing.update(reaction, theme: theme.current)
                chip = existing
            } else {
                let created = ReactionChipControl(reaction: reaction, currentProfileID: currentProfileID, theme: theme.current,
                    onToggle: onToggle,
                    onSizeChange: { [weak self] in
                        guard let self, !self.disposed else { return }
                        self.reflow(availableWidth: self.root.actualWidth)
                    })
                chips[reaction.emoji] = created
                chip = created
            }
            items.append(chip.button)
            widths.append(estimatedChipWidth(reaction))
        }
        for emoji in chips.keys.filter({ !activeEmoji.contains($0) }) {
            if let chip = chips.removeValue(forKey: emoji) { chip.dispose() }
        }
        if !message.reactions.isEmpty {
            items.append(ensureAddButton())
            widths.append(28)
        }
        let itemsChanged = reactionItems.count != items.count || zip(reactionItems, items).contains { $0.0 !== $0.1 }
        reactionItems = items
        estimatedItemWidths = widths
        reflow(availableWidth: root.actualWidth, force: itemsChanged)
    }

    private func pickerClosed() {
        guard !disposed else { return }
        let applyPendingEmptyState = pendingEmptyState
        pendingEmptyState = false
        if applyPendingEmptyState, let latestMessage {
            update(message: latestMessage)
        }
        onPickerClosed?()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        onPickerClosed = nil
        pendingEmptyState = false
        events.forEach { $0.dispose() }
        events.removeAll()
        picker?.dispose()
        picker = nil
        theme.dispose()
        for row in rowPanels { row.children.clear() }
        rowPanels.removeAll()
        for chip in chips.values { chip.dispose() }
        chips.removeAll()
        reactionItems.removeAll()
        estimatedItemWidths.removeAll()
        assignedRowCounts.removeAll()
        root.children.clear()
        for control in retainedElements {
            (control as? Panel)?.children.clear()
            (control as? ContentControl)?.content = nil
        }
        retainedElements.removeAll()
        addButtonControl = nil
    }

    private func estimatedChipWidth(_ reaction: MessageReaction) -> Double {
        let digits = max(1, String(reaction.count).count)
        return 8 + 8 + 2 + 20 + 4 + Double(digits) * 7.5
    }

    private func computedRowCounts(availableWidth: Double) -> [Int] {
        guard !reactionItems.isEmpty else { return [] }
        guard availableWidth > 0 else { return [reactionItems.count] }
        var counts: [Int] = []
        var count = 0
        var width = 0.0
        for (index, estimatedWidth) in estimatedItemWidths.enumerated() {
            let measuredWidth = reactionItems[index].actualWidth
            let itemWidth = measuredWidth > 0 ? measuredWidth : estimatedWidth
            let nextWidth = count == 0 ? itemWidth : width + 6 + itemWidth
            if count > 0 && nextWidth > availableWidth {
                counts.append(count)
                count = 1
                width = itemWidth
            } else {
                count += 1
                width = nextWidth
            }
        }
        if count > 0 { counts.append(count) }
        return counts
    }

    private func reflow(availableWidth: Double, force: Bool = false) {
        guard !disposed else { return }
        if pendingEmptyState, picker?.isOpen == true { return }
        let counts = computedRowCounts(availableWidth: availableWidth)
        guard force || counts != assignedRowCounts else { return }
        assignedRowCounts = counts
        for row in rowPanels { row.children.clear() }
        rowPanels.removeAll()
        root.children.clear()
        var index = 0
        for count in counts {
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 6
            row.horizontalAlignment = .left
            for _ in 0..<count {
                row.children.append(reactionItems[index])
                index += 1
            }
            rowPanels.append(row)
            root.children.append(row)
        }
    }

    private func ensureAddButton() -> Button {
        if let addButtonControl { return addButtonControl }
        let button = Button()
        button.width = 28
        button.height = 28
        button.minWidth = 0
        button.minHeight = 0
        button.padding = thickness(0)
        button.borderThickness = thickness(1)
        button.cornerRadius = corners(14)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        theme.bind(button) { control, value in
            control.borderBrush = WindowsTimelineTheme.primary(value, alpha: 35)
            control.background = WindowsTimelineTheme.primary(value, alpha: 5)
        }

        let content = Grid()
        content.width = 28
        content.height = 28
        let smile = TextBlock()
        smile.text = "\u{E76E}"
        smile.fontFamily = FontFamily("Segoe Fluent Icons")
        smile.fontSize = 12
        smile.horizontalAlignment = .center
        smile.verticalAlignment = .center
        smile.margin = .init(left: 0, top: 0, right: 3, bottom: 2)
        theme.bind(smile) { control, value in
            control.foreground = WindowsTimelineTheme.primary(value, alpha: 190)
        }
        content.children.append(smile)
        let plus = TextBlock()
        plus.text = "+"
        plus.fontSize = 9
        plus.fontWeight = .init(weight: 700)
        plus.horizontalAlignment = .right
        plus.verticalAlignment = .bottom
        plus.margin = .init(left: 0, top: 0, right: 4, bottom: 2)
        theme.bind(plus) { control, value in
            control.foreground = WindowsTimelineTheme.primary(value, alpha: 190)
        }
        content.children.append(plus)
        button.content = content

        try? ToolTipService.setToolTip(button, "リアクションを追加")
        try? AutomationProperties.setName(button, "リアクションを追加")
        events.append(button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.showPicker(anchoredTo: self.root)
        })
        events.append(button.sizeChanged.addHandler { [weak self, weak button] _, _ in
            guard let self, let button, !self.disposed, button.actualWidth > 0 else { return }
            self.reflow(availableWidth: self.root.actualWidth)
        })
        retainedElements.append(button)
        retainedElements.append(content)
        retainedElements.append(smile)
        retainedElements.append(plus)
        addButtonControl = button
        return button
    }

    @MainActor
    private final class ReactionChipControl {
        let button = Button()
        private let content = StackPanel()
        private let emojiText = TextBlock()
        private let countText = TextBlock()
        private var events: [EventCleanup] = []
        private var reaction: MessageReaction
        private let currentProfileID: String?
        private let onToggle: (String) -> Void
        private let onSizeChange: () -> Void
        private var disposed = false

        init(reaction: MessageReaction, currentProfileID: String?, theme value: ElementTheme,
             onToggle: @escaping (String) -> Void, onSizeChange: @escaping () -> Void) {
            self.reaction = reaction
            self.currentProfileID = currentProfileID
            self.onToggle = onToggle
            self.onSizeChange = onSizeChange
            button.height = 28
            button.minWidth = 0
            button.minHeight = 0
            button.padding = .init(left: 8, top: 2, right: 8, bottom: 2)
            button.borderThickness = .init(left: 1, top: 1, right: 1, bottom: 1)
            button.cornerRadius = .init(topLeft: 14, topRight: 14, bottomRight: 14, bottomLeft: 14)
            button.horizontalContentAlignment = .center
            button.verticalContentAlignment = .center

            content.orientation = .horizontal
            content.spacing = 4
            emojiText.fontFamily = FontFamily("Segoe UI Emoji")
            emojiText.fontSize = 15
            emojiText.verticalAlignment = .center
            content.children.append(emojiText)
            countText.fontSize = 12
            countText.verticalAlignment = .center
            content.children.append(countText)
            button.content = content

            events.append(button.click.addHandler { [weak self] _, _ in
                guard let self, !self.disposed else { return }
                self.onToggle(self.reaction.emoji)
            })
            events.append(button.sizeChanged.addHandler { [weak self] _, _ in
                guard let self, !self.disposed, self.button.actualWidth > 0 else { return }
                self.onSizeChange()
            })
            update(reaction, theme: value)
        }

        func update(_ reaction: MessageReaction, theme value: ElementTheme) {
            guard !disposed else { return }
            self.reaction = reaction
            emojiText.text = reaction.emoji
            countText.text = String(reaction.count)
            let tooltip = "\(reaction.emoji) \(reaction.count)人"
            try? ToolTipService.setToolTip(button, tooltip)
            try? AutomationProperties.setName(button, tooltip)
            applyTheme(value)
        }

        func applyTheme(_ value: ElementTheme) {
            guard !disposed else { return }
            countText.foreground = WindowsTimelineTheme.primary(value, alpha: 170)
            applyStyle(value)
        }

        func dispose() {
            guard !disposed else { return }
            disposed = true
            events.forEach { $0.dispose() }
            events.removeAll()
            button.content = nil
            content.children.clear()
        }

        private func applyStyle(_ value: ElementTheme) {
            guard !disposed else { return }
            if ReactionRules.hasReacted(reaction, profileID: currentProfileID) {
                button.borderBrush = WindowsTimelineTheme.accent(value)
                button.background = WindowsReactionBrushes.accentTint(value)
            } else {
                button.borderBrush = WindowsTimelineTheme.primary(value, alpha: 35)
                button.background = WindowsTimelineTheme.primary(value, alpha: 8)
            }
        }
    }

    private func thickness(_ value: Double) -> Thickness {
        .init(left: value, top: value, right: value, bottom: value)
    }

    private func corners(_ value: Double) -> CornerRadius {
        .init(topLeft: value, topRight: value, bottomRight: value, bottomLeft: value)
    }
}
