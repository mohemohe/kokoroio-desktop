import EmojiData
import Foundation
import KokoroCore
import SwiftUI

struct EmojiPickerView: View {
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var selectedCategoryID = EmojiPickerView.catalogCategories.first?.id ?? ""
    @FocusState private var isSearchFocused: Bool

    private static let pickerItems: [EmojiPickerItem] = EmojiData.all.map { emoji in
        var shortNames: [String] = []
        for shortName in [emoji.shortName] + emoji.shortNames where !shortNames.contains(shortName) {
            shortNames.append(shortName)
        }
        return EmojiPickerItem(
            character: emoji.character,
            name: emoji.name,
            shortNames: shortNames,
            category: emoji.category,
            sortOrder: emoji.sortOrder
        )
    }
    private static let catalogCategories = EmojiPickerCatalog.categories(from: pickerItems)

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 8)

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedQuery.isEmpty
    }

    private var selectedCategory: EmojiPickerCategory? {
        Self.catalogCategories.first { $0.id == selectedCategoryID } ?? Self.catalogCategories.first
    }

    private var displayedItems: [EmojiPickerItem] {
        if isSearching {
            return EmojiPickerCatalog.search(query, in: Self.pickerItems)
        }
        return selectedCategory?.items ?? []
    }

    private var sectionTitle: String {
        isSearching ? "検索結果" : selectedCategory?.title ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("絵文字を検索", text: $query)
                .textFieldStyle(.roundedBorder)
                .scaledFont(size: 12)
                .focused($isSearchFocused)
                .accessibilityLabel("絵文字を検索")

            categoryBar

            Text(sectionTitle)
                .scaledFont(size: 11, weight: .medium)
                .foregroundStyle(.secondary)

            emojiGrid
        }
        .padding(12)
        .frame(width: 340, height: 360)
        .onAppear { isSearchFocused = true }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            isSearchFocused = true
        }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Self.catalogCategories) { category in
                    let isSelected = category.id == selectedCategory?.id
                    Button {
                        selectedCategoryID = category.id
                    } label: {
                        Text(category.icon)
                            .font(.system(size: 18))
                            .frame(width: 30, height: 30)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.5) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(category.title)
                    .accessibilityLabel(category.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 1)
        }
        .frame(height: 32)
    }

    private var emojiGrid: some View {
        ScrollView {
            if isSearching && displayedItems.isEmpty {
                Text("見つかりません")
                    .scaledFont(size: 12)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 4) {
                    ForEach(displayedItems, id: \.character) { item in
                        Button {
                            onSelect(item.character)
                        } label: {
                            Text(item.character)
                                .font(.system(size: 22))
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(item.name)
                        .accessibilityLabel(item.name)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
