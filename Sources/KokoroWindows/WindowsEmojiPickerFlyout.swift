import Foundation
import KokoroCore
import UWP
import WinUI
import WindowsFoundation

enum WindowsReactionBrushes {
    static func accent(_ theme: ElementTheme, alpha: UInt8) -> SolidColorBrush {
        theme == .dark
            ? SolidColorBrush(.init(a: alpha, r: 196, g: 166, b: 245))
            : SolidColorBrush(.init(a: alpha, r: 110, g: 74, b: 168))
    }

    static func accentTint(_ theme: ElementTheme) -> SolidColorBrush {
        accent(theme, alpha: theme == .dark ? 44 : 28)
    }
}

/// Custom emoji picker shown in a WinUI Flyout. The expensive grid is built
/// only while the flyout is open and contains at most one category or search page.
@MainActor
final class WindowsEmojiPickerFlyout {
    private let items: [EmojiPickerItem]
    private let categories: [EmojiPickerCategory]
    private let onSelect: (String) -> Void
    private let flyout = Flyout()
    private let theme = WindowsTimelineTheme()
    private var shell: StackPanel?
    private var searchBox: TextBox?
    private var tabPanel: StackPanel?
    private var tabScroll: ScrollViewer?
    private var sectionTitle: TextBlock?
    private var scroll: ScrollViewer?
    private var emojiGrid: StackPanel?
    private var persistentEvents: [EventCleanup] = []
    private var contentEvents: [EventCleanup] = []
    private var dynamicControls: [FrameworkElement] = []
    private var selectedCategoryID: String?
    private var updatingSearch = false
    private var disposed = false

    private(set) var isOpen = false
    var onClosed: (() -> Void)?

    init(items: [EmojiPickerItem] = WindowsEmojiCatalog.pickerItems, onSelect: @escaping (String) -> Void) {
        let categories = EmojiPickerCatalog.categories(from: items)
        self.items = items
        self.categories = categories
        self.selectedCategoryID = categories.first?.id
        self.onSelect = onSelect
        persistentEvents.append(flyout.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.isOpen = false
            self.clearDynamicContent()
            self.onClosed?()
        })
    }

    func show(anchoredTo target: FrameworkElement) {
        guard !disposed else { return }
        ensureBuilt()
        resetForDisplay()
        let wasOpen = isOpen
        do {
            try flyout.showAt(target)
            isOpen = true
        } catch {
            isOpen = wasOpen
        }
    }

    func applyTheme(_ value: ElementTheme) {
        let previous = theme.current
        theme.apply(value)
        if theme.current != previous { rebuildContent() }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        try? flyout.hide()
        isOpen = false
        onClosed = nil
        persistentEvents.forEach { $0.dispose() }
        persistentEvents.removeAll()
        clearDynamicContent()
        scroll?.content = nil
        flyout.content = nil
        shell?.children.clear()
        shell = nil
        searchBox = nil
        tabPanel = nil
        tabScroll?.content = nil
        tabScroll = nil
        sectionTitle = nil
        scroll = nil
        emojiGrid = nil
        theme.dispose()
    }

    private func ensureBuilt() {
        guard shell == nil else { return }
        let shell = StackPanel()
        shell.width = 320
        shell.spacing = 8

        let search = TextBox()
        search.placeholderText = "絵文字を検索"
        search.fontSize = 12
        search.minWidth = 0
        try? AutomationProperties.setName(search, "絵文字を検索")
        shell.children.append(search)

        let tabs = StackPanel()
        tabs.orientation = .horizontal
        tabs.spacing = 3
        let tabScroll = ScrollViewer()
        tabScroll.height = 34
        tabScroll.horizontalScrollBarVisibility = .auto
        tabScroll.horizontalScrollMode = .enabled
        tabScroll.verticalScrollBarVisibility = .disabled
        tabScroll.verticalScrollMode = .disabled
        tabScroll.content = tabs
        shell.children.append(tabScroll)

        let section = TextBlock()
        section.fontSize = 11
        section.opacity = 0.7
        shell.children.append(section)

        let grid = StackPanel()
        grid.spacing = 2
        let scroll = ScrollViewer()
        scroll.width = 320
        scroll.height = 300
        scroll.horizontalScrollBarVisibility = .disabled
        scroll.horizontalScrollMode = .disabled
        scroll.verticalScrollBarVisibility = .auto
        scroll.content = grid
        shell.children.append(scroll)

        persistentEvents.append(search.textChanged.addHandler { [weak self] _, _ in
            guard let self, !self.updatingSearch else { return }
            self.rebuildContent()
        })
        theme.bind(search) { control, value in
            control.foreground = WindowsTimelineTheme.primary(value)
        }
        theme.bind(section) { control, value in
            control.foreground = WindowsTimelineTheme.primary(value, alpha: 180)
        }

        flyout.content = shell
        self.shell = shell
        searchBox = search
        tabPanel = tabs
        self.tabScroll = tabScroll
        sectionTitle = section
        self.scroll = scroll
        emojiGrid = grid
    }

    private func resetForDisplay() {
        updatingSearch = true
        searchBox?.text = ""
        updatingSearch = false
        if selectedCategoryID == nil || categories.contains(where: { $0.id == selectedCategoryID }) == false {
            selectedCategoryID = categories.first?.id
        }
        rebuildContent()
    }

    private func rebuildContent() {
        guard !disposed, let tabPanel, let emojiGrid, let sectionTitle else { return }
        clearDynamicContent()

        for category in categories {
            tabPanel.children.append(categoryTab(category))
        }

        let query = searchBox?.text ?? ""
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visibleItems: [EmojiPickerItem]
        if searching {
            sectionTitle.text = "検索結果"
            visibleItems = EmojiPickerCatalog.search(query, in: items)
        } else {
            let category = categories.first { $0.id == selectedCategoryID } ?? categories.first
            selectedCategoryID = category?.id
            sectionTitle.text = category?.title ?? ""
            visibleItems = category?.items ?? []
        }

        guard !visibleItems.isEmpty else {
            let empty = TextBlock()
            empty.text = "見つかりません"
            empty.fontSize = 12
            empty.opacity = 0.65
            empty.horizontalAlignment = .center
            empty.margin = .init(left: 0, top: 48, right: 0, bottom: 0)
            empty.foreground = WindowsTimelineTheme.primary(theme.current, alpha: 180)
            emojiGrid.children.append(empty)
            dynamicControls.append(empty)
            return
        }

        for start in stride(from: 0, to: visibleItems.count, by: 8) {
            let row = StackPanel()
            row.orientation = .horizontal
            row.spacing = 2
            row.horizontalAlignment = .center
            let end = min(start + 8, visibleItems.count)
            for item in visibleItems[start..<end] {
                row.children.append(emojiButton(item))
            }
            emojiGrid.children.append(row)
            dynamicControls.append(row)
        }
    }

    private func categoryTab(_ category: EmojiPickerCategory) -> Button {
        let button = Button()
        button.width = 30
        button.height = 30
        button.minWidth = 0
        button.minHeight = 0
        button.padding = thickness(0)
        button.borderThickness = thickness(1)
        button.cornerRadius = corners(15)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center
        let selected = category.id == selectedCategoryID
        if selected {
            button.borderBrush = WindowsTimelineTheme.accent(theme.current)
            button.background = WindowsReactionBrushes.accentTint(theme.current)
        } else {
            button.borderBrush = WindowsTimelineTheme.primary(theme.current, alpha: 0)
            button.background = WindowsTimelineTheme.primary(theme.current, alpha: 0)
        }

        let icon = TextBlock()
        icon.text = category.icon
        icon.fontFamily = FontFamily("Segoe UI Emoji")
        icon.fontSize = 15
        icon.horizontalAlignment = .center
        icon.verticalAlignment = .center
        button.content = icon
        try? ToolTipService.setToolTip(button, category.title)
        try? AutomationProperties.setName(button, category.title)
        contentEvents.append(button.click.addHandler { [weak self] _, _ in
            self?.selectCategory(category.id)
        })
        dynamicControls.append(button)
        dynamicControls.append(icon)
        return button
    }

    private func emojiButton(_ item: EmojiPickerItem) -> Button {
        let button = Button()
        button.width = 36
        button.height = 36
        button.minWidth = 0
        button.minHeight = 0
        button.padding = thickness(0)
        button.borderThickness = thickness(0)
        button.cornerRadius = corners(6)
        button.background = WindowsTimelineTheme.primary(theme.current, alpha: 0)
        button.horizontalContentAlignment = .center
        button.verticalContentAlignment = .center

        let text = TextBlock()
        text.text = item.character
        text.fontFamily = FontFamily("Segoe UI Emoji")
        text.fontSize = 20
        text.horizontalAlignment = .center
        text.verticalAlignment = .center
        button.content = text
        try? AutomationProperties.setName(button, item.name)
        contentEvents.append(button.click.addHandler { [weak self] _, _ in
            self?.select(item.character)
        })
        dynamicControls.append(button)
        dynamicControls.append(text)
        return button
    }

    private func selectCategory(_ id: String) {
        guard !disposed else { return }
        selectedCategoryID = id
        updatingSearch = true
        searchBox?.text = ""
        updatingSearch = false
        rebuildContent()
    }

    private func select(_ emoji: String) {
        guard !disposed else { return }
        try? flyout.hide()
        onSelect(emoji)
    }

    private func clearDynamicContent() {
        contentEvents.forEach { $0.dispose() }
        contentEvents.removeAll()
        tabPanel?.children.clear()
        emojiGrid?.children.clear()
        for control in dynamicControls {
            (control as? Panel)?.children.clear()
            (control as? ContentControl)?.content = nil
        }
        dynamicControls.removeAll()
    }

    private func thickness(_ value: Double) -> Thickness {
        .init(left: value, top: value, right: value, bottom: value)
    }

    private func corners(_ value: Double) -> CornerRadius {
        .init(topLeft: value, topRight: value, bottomRight: value, bottomLeft: value)
    }
}
