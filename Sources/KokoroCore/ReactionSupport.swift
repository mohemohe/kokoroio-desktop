import Foundation

public enum ReactionRules {
    public static let maximumKinds: Int = 20

    public enum Action: Equatable, Sendable {
        case add
        case remove
    }

    public static func canReact(to message: Message) -> Bool {
        !message.isDeleted
    }

    public static func hasReacted(_ reaction: MessageReaction, profileID: String?) -> Bool {
        guard let profileID else { return false }
        return reaction.profileIDs.contains(profileID)
    }

    public static func toggleAction(for emoji: String, in message: Message, profileID: String?) -> Action {
        if message.reactions.contains(where: { $0.emoji == emoji && hasReacted($0, profileID: profileID) }) { return .remove }
        return .add
    }

    public static func exceedsKindLimit(adding emoji: String, to message: Message) -> Bool {
        !message.reactions.contains(where: { $0.emoji == emoji }) && message.reactions.count >= maximumKinds
    }

    public static func message(fromReactionEventPayload payload: Data) -> Message? {
        guard let envelope = try? APIJSON.decoder().decode(ReactionEventEnvelope.self, from: payload) else { return nil }
        return envelope.message
    }

    public static let reactionEventNames: Set<String> = ["reaction_added", "reaction_removed"]

    private struct ReactionEventEnvelope: Decodable {
        let message: Message?
    }
}

public struct EmojiPickerItem: Hashable, Sendable {
    public let character: String
    public let name: String
    public let shortNames: [String]
    public let category: String
    public let sortOrder: Int

    public init(character: String, name: String, shortNames: [String], category: String, sortOrder: Int) {
        self.character = character
        self.name = name
        self.shortNames = shortNames
        self.category = category
        self.sortOrder = sortOrder
    }
}

public struct EmojiPickerCategory: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let items: [EmojiPickerItem]
    public var icon: String { items.first?.character ?? "" }

    public init(id: String, title: String, items: [EmojiPickerItem]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

public enum EmojiPickerCatalog {
    public static let maximumSearchResults: Int = 120

    public static func categories(from items: [EmojiPickerItem]) -> [EmojiPickerCategory] {
        let usableItems = items.filter { $0.category != "Component" }
        var result: [EmojiPickerCategory] = []
        var knownCategoryNames = Set<String>()
        for definition in orderedCategories {
            knownCategoryNames.insert(definition.id)
            let categoryItems = sortedBySortOrder(usableItems.filter { $0.category == definition.id })
            if !categoryItems.isEmpty {
                result.append(EmojiPickerCategory(id: definition.id, title: definition.title, items: categoryItems))
            }
        }
        let unknownCategoryNames = Set(usableItems.map(\.category)).subtracting(knownCategoryNames).sorted()
        for name in unknownCategoryNames {
            let categoryItems = sortedBySortOrder(usableItems.filter { $0.category == name })
            if !categoryItems.isEmpty {
                result.append(EmojiPickerCategory(id: name, title: name, items: categoryItems))
            }
        }
        return result
    }

    public static func search(_ query: String, in items: [EmojiPickerItem], limit: Int = maximumSearchResults) -> [EmojiPickerItem] {
        let normalizedQuery = normalizedSearchText(query)
        guard !normalizedQuery.isEmpty, limit > 0 else { return [] }
        var fullPrefixMatches: [EmojiPickerItem] = []
        var wordPrefixMatches: [EmojiPickerItem] = []
        var substringMatches: [EmojiPickerItem] = []
        for item in items where item.category != "Component" {
            let candidates = item.shortNames.map { normalizedSearchText($0) } + [normalizedSearchText(item.name)]
            if candidates.contains(where: { $0.hasPrefix(normalizedQuery) }) {
                fullPrefixMatches.append(item)
            } else if candidates.contains(where: { candidate in
                candidate.split(whereSeparator: { $0.isWhitespace }).contains(where: { String($0).hasPrefix(normalizedQuery) })
            }) {
                wordPrefixMatches.append(item)
            } else if candidates.contains(where: { $0.contains(normalizedQuery) }) {
                substringMatches.append(item)
            }
        }
        var result: [EmojiPickerItem] = []
        var seenCharacters = Set<String>()
        for item in sortedBySortOrder(fullPrefixMatches) + sortedBySortOrder(wordPrefixMatches) + sortedBySortOrder(substringMatches) {
            guard seenCharacters.insert(item.character).inserted else { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    private static let orderedCategories: [(id: String, title: String)] = [
        (id: "Smileys & Emotion", title: "顔・感情"),
        (id: "People & Body", title: "人・体"),
        (id: "Animals & Nature", title: "動物・自然"),
        (id: "Food & Drink", title: "食べ物・飲み物"),
        (id: "Travel & Places", title: "旅行・場所"),
        (id: "Activities", title: "活動"),
        (id: "Objects", title: "物"),
        (id: "Symbols", title: "記号"),
        (id: "Flags", title: "旗")
    ]

    private static func normalizedSearchText(_ text: String) -> String {
        text.replacingOccurrences(of: "_", with: " ").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sortedBySortOrder(_ items: [EmojiPickerItem]) -> [EmojiPickerItem] {
        items.enumerated().sorted { left, right in
            left.element.sortOrder == right.element.sortOrder ? left.offset < right.offset : left.element.sortOrder < right.element.sortOrder
        }.map(\.element)
    }
}
