import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import KokoroCore

final class ReactionTests: XCTestCase {
    private var session: URLSession!
    private let baseURL = URL(string: "https://chat.example.test/prefix")!
    private let token = "private-test-token"

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReactionAPIURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        ReactionAPIURLProtocol.handler = nil
        super.tearDown()
    }

    private var client: APIClient { APIClient(baseURL: baseURL, token: token, session: session) }

    func testMessageDecodesReactionsAndProfileIDs() throws {
        let message = try APIJSON.decoder().decode(Message.self, from: Data(Self.messageWithReactions.utf8))
        XCTAssertEqual(message.id, 42)
        XCTAssertEqual(message.reactions.count, 1)
        let reaction = try XCTUnwrap(message.reactions.first)
        XCTAssertEqual(reaction.emoji, "👍")
        XCTAssertEqual(reaction.count, 2)
        XCTAssertEqual(reaction.profileIDs, ["A", "B"])
    }

    func testMessageWithoutReactionsKeyDecodesEmptyReactions() throws {
        let message = try APIJSON.decoder().decode(Message.self, from: Data(Self.messageWithoutReactions.utf8))
        XCTAssertEqual(message.id, 42)
        XCTAssertEqual(message.reactions, [])
    }

    func testMessageReactionRoundTripUsesProfileIDsKey() throws {
        let reaction = MessageReaction(emoji: "❤️", count: 2, profileIDs: ["A", "B"])
        let data = try JSONEncoder().encode(reaction)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["emoji"] as? String, "❤️")
        XCTAssertEqual(object["count"] as? Int, 2)
        XCTAssertEqual(object["profile_ids"] as? [String], ["A", "B"])
        XCTAssertNil(object["profileIDs"])
        XCTAssertEqual(try JSONDecoder().decode(MessageReaction.self, from: data), reaction)
    }

    func testReactionRequestsUseMethodAuthenticationExactEncodedURLAndDecodeMessage() async throws {
        let cases: [(emoji: String, encoded: String)] = [
            ("👍", "%F0%9F%91%8D"),
            ("👍🏽", "%F0%9F%91%8D%F0%9F%8F%BD"),
            ("❤️", "%E2%9D%A4%EF%B8%8F"),
            ("👨‍👩‍👧", "%F0%9F%91%A8%E2%80%8D%F0%9F%91%A9%E2%80%8D%F0%9F%91%A7")
        ]
        for (emoji, encoded) in cases {
            try await verifyReactionRequest(method: "PUT", emoji: emoji, encodedEmoji: encoded)
            try await verifyReactionRequest(method: "DELETE", emoji: emoji, encodedEmoji: encoded)
        }
    }

    func testInvalidReactionInputsThrowBeforeSending() async throws {
        var requests = 0
        ReactionAPIURLProtocol.handler = { _ in
            requests += 1
            return (500, Data())
        }
        let cases: [(messageID: Int, emoji: String)] = [(0, "👍"), (42, ""), (42, "a/b")]
        for (messageID, emoji) in cases {
            for method in ["PUT", "DELETE"] {
                requests = 0
                do {
                    if method == "PUT" {
                        _ = try await client.addReaction(messageID: messageID, emoji: emoji)
                    } else {
                        _ = try await client.removeReaction(messageID: messageID, emoji: emoji)
                    }
                    XCTFail("Expected invalid identifier")
                } catch {
                    XCTAssertEqual(error as? APIError, .invalidIdentifier)
                }
                XCTAssertEqual(requests, 0)
            }
        }
    }

    func testReactionsRequestUsesGetAuthenticationExactPathAndDecodesIgnoringProfiles() async throws {
        var requests = 0
        ReactionAPIURLProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Access-Token"), self.token)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(request.url?.absoluteString, "https://chat.example.test/prefix/api/v1/messages/42/reactions")
            XCTAssertNil(request.url?.query)
            return (200, Data(Self.reactionsWithProfiles.utf8))
        }

        let reactions = try await client.reactions(messageID: 42)
        XCTAssertEqual(reactions, [
            MessageReaction(emoji: "👍", count: 2, profileIDs: ["A", "B"]),
            MessageReaction(emoji: "❤️", count: 1, profileIDs: ["B"])
        ])
        XCTAssertEqual(requests, 1)
    }

    func testInvalidReactionsMessageIDThrowsBeforeSending() async throws {
        var requests = 0
        ReactionAPIURLProtocol.handler = { _ in
            requests += 1
            return (500, Data())
        }
        for messageID in [0, -1] {
            requests = 0
            do {
                _ = try await client.reactions(messageID: messageID)
                XCTFail("Expected invalid identifier")
            } catch {
                XCTAssertEqual(error as? APIError, .invalidIdentifier)
            }
            XCTAssertEqual(requests, 0)
        }
    }

    func testCanReactOnlyForActiveMessages() {
        XCTAssertTrue(ReactionRules.canReact(to: makeMessage(status: "active")))
        XCTAssertFalse(ReactionRules.canReact(to: makeMessage(status: "deleted")))
    }

    func testHasReactedRequiresProfileIDMembership() {
        let reaction = MessageReaction(emoji: "👍", count: 2, profileIDs: ["A", "B"])
        XCTAssertTrue(ReactionRules.hasReacted(reaction, profileID: "A"))
        XCTAssertTrue(ReactionRules.hasReacted(reaction, profileID: "B"))
        XCTAssertFalse(ReactionRules.hasReacted(reaction, profileID: "C"))
        XCTAssertFalse(ReactionRules.hasReacted(reaction, profileID: nil))
    }

    func testToggleActionRemovesOnlyWhenCurrentProfileReacted() {
        let message = makeMessage(reactions: [
            MessageReaction(emoji: "👍", count: 2, profileIDs: ["A", "B"]),
            MessageReaction(emoji: "❤️", count: 1, profileIDs: ["B"])
        ])
        XCTAssertEqual(ReactionRules.toggleAction(for: "👍", in: message, profileID: "A"), .remove)
        XCTAssertEqual(ReactionRules.toggleAction(for: "❤️", in: message, profileID: "A"), .add)
        XCTAssertEqual(ReactionRules.toggleAction(for: "🎉", in: message, profileID: "A"), .add)
        XCTAssertEqual(ReactionRules.toggleAction(for: "👍", in: message, profileID: nil), .add)
    }

    func testExceedsKindLimitOnlyForNewEmojiAtTwentyKinds() {
        XCTAssertEqual(ReactionRules.maximumKinds, 20)
        let twentyKinds = (0..<ReactionRules.maximumKinds).map {
            MessageReaction(emoji: "emoji-\($0)", count: 1, profileIDs: [])
        }
        let fullMessage = makeMessage(reactions: twentyKinds)
        XCTAssertTrue(ReactionRules.exceedsKindLimit(adding: "new-emoji", to: fullMessage))
        XCTAssertFalse(ReactionRules.exceedsKindLimit(adding: "emoji-0", to: fullMessage))

        let nearlyFullMessage = makeMessage(reactions: Array(twentyKinds.dropFirst()))
        XCTAssertFalse(ReactionRules.exceedsKindLimit(adding: "new-emoji", to: nearlyFullMessage))
    }

    func testReactionEventPayloadDecodingAndEventNames() throws {
        let validPayload = Data("{\"message\":\(Self.messageWithReactions)}".utf8)
        let message = try XCTUnwrap(ReactionRules.message(fromReactionEventPayload: validPayload))
        XCTAssertEqual(message.id, 42)
        XCTAssertEqual(message.reactions.first?.emoji, "👍")

        XCTAssertNil(ReactionRules.message(fromReactionEventPayload: Data("{}".utf8)))
        XCTAssertNil(ReactionRules.message(fromReactionEventPayload: Data("not json".utf8)))
        XCTAssertNil(ReactionRules.message(fromReactionEventPayload: Data(#"{"message":"invalid"}"#.utf8)))
        XCTAssertEqual(ReactionRules.reactionEventNames, ["reaction_added", "reaction_removed"])
    }

    func testPickerCategoriesUseKnownOrderJapaneseTitlesAndSortItems() {
        let items = [
            pickerItem(character: "🏽", name: "skin tone", shortNames: ["skin_tone"], category: "Component", sortOrder: -1),
            pickerItem(character: "🧪", name: "unknown", shortNames: ["unknown"], category: "Unknown Category", sortOrder: 0),
            pickerItem(character: "😀", name: "grinning face", shortNames: ["grinning_face"], category: "Smileys & Emotion", sortOrder: 2),
            pickerItem(character: "💡", name: "light bulb", shortNames: ["light_bulb"], category: "Objects", sortOrder: 0),
            pickerItem(character: "🐱", name: "cat", shortNames: ["cat"], category: "Animals & Nature", sortOrder: 0),
            pickerItem(character: "🏳️", name: "flag", shortNames: ["flag"], category: "Flags", sortOrder: 0),
            pickerItem(character: "👋", name: "wave", shortNames: ["wave"], category: "People & Body", sortOrder: 0),
            pickerItem(character: "❤️", name: "heart", shortNames: ["heart"], category: "Symbols", sortOrder: 0),
            pickerItem(character: "🍎", name: "apple", shortNames: ["apple"], category: "Food & Drink", sortOrder: 0),
            pickerItem(character: "⚽", name: "soccer", shortNames: ["soccer"], category: "Activities", sortOrder: 0),
            pickerItem(character: "🚗", name: "car", shortNames: ["car"], category: "Travel & Places", sortOrder: 0),
            pickerItem(character: "😁", name: "beaming face", shortNames: ["beaming_face"], category: "Smileys & Emotion", sortOrder: 1)
        ]
        let categories = EmojiPickerCatalog.categories(from: items)
        XCTAssertEqual(categories.map(\.id), [
            "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Travel & Places",
            "Activities", "Objects", "Symbols", "Flags", "Unknown Category"
        ])
        XCTAssertEqual(categories.map(\.title), [
            "顔・感情", "人・体", "動物・自然", "食べ物・飲み物", "旅行・場所", "活動", "物", "記号", "旗", "Unknown Category"
        ])
        XCTAssertEqual(categories.first?.items.map(\.character), ["😁", "😀"])
        XCTAssertEqual(categories.first?.icon, "😁")
        XCTAssertEqual(categories.last?.id, "Unknown Category")
        XCTAssertFalse(categories.contains { $0.id == "Component" })
    }

    func testPickerSearchReturnsEmptyForBlankQuery() {
        let items = [pickerItem(character: "😀", name: "grinning face", shortNames: ["grinning_face"], category: "Smileys & Emotion", sortOrder: 1)]
        XCTAssertTrue(EmojiPickerCatalog.search("", in: items).isEmpty)
        XCTAssertTrue(EmojiPickerCatalog.search(" \n\t ", in: items).isEmpty)
    }

    func testPickerSearchMatchesNamesCaseInsensitivelyAndUnderscoresAsSpaces() {
        let hand = pickerItem(character: "✋", name: "raised hand", shortNames: ["raising_hand"], category: "People & Body", sortOrder: 1)
        let star = pickerItem(character: "🌟", name: "glowing star", shortNames: ["star"], category: "Symbols", sortOrder: 2)
        XCTAssertEqual(EmojiPickerCatalog.search("RAISING hand", in: [hand]).map(\.character), ["✋"])
        XCTAssertEqual(EmojiPickerCatalog.search("GLOWING", in: [star]).map(\.character), ["🌟"])
    }

    func testPickerSearchTreatsQueryUnderscoresAsSpacesInFullPrefixTier() {
        let slightlySmilingFace = pickerItem(character: "🙂", name: "smile", shortNames: ["slightly_smiling_face"], category: "Smileys & Emotion", sortOrder: 10)
        let substringOnly = pickerItem(character: "😀", name: "a slightly smiling face", shortNames: ["a_slightly_smiling_face"], category: "Smileys & Emotion", sortOrder: 1)
        let items = [substringOnly, slightlySmilingFace]
        for query in ["slightly_smiling_face", "slightly smiling"] {
            XCTAssertEqual(EmojiPickerCatalog.search(query, in: items).map(\.character), ["🙂", "😀"])
        }
    }

    func testPickerSearchRanksFullPrefixWordPrefixThenSubstringAndSortsGroups() {
        let fullPrefixLow = pickerItem(character: "😍", name: "smiling face with heart eyes", shortNames: ["heart_eyes"], category: "Smileys & Emotion", sortOrder: 10)
        let fullPrefixHigh = pickerItem(character: "😘", name: "face blowing a heart kiss", shortNames: ["heart_kiss"], category: "Smileys & Emotion", sortOrder: 20)
        let wordPrefixLow = pickerItem(character: "💔", name: "broken heart", shortNames: ["broken_heart"], category: "Smileys & Emotion", sortOrder: 1)
        let wordPrefixHigh = pickerItem(character: "🥰", name: "smiling face with 3 hearts", shortNames: ["smiling_face_with_3_hearts"], category: "Smileys & Emotion", sortOrder: 2)
        let substringLow = pickerItem(character: "❤️", name: "wholehearted", shortNames: ["wholehearted"], category: "Symbols", sortOrder: 1)
        let substringHigh = pickerItem(character: "🖤", name: "sweethearted", shortNames: ["sweethearted"], category: "Symbols", sortOrder: 2)
        let items = [substringHigh, wordPrefixHigh, fullPrefixHigh, substringLow, fullPrefixLow, wordPrefixLow]
        XCTAssertEqual(EmojiPickerCatalog.search("heart", in: items).map(\.character), ["😍", "😘", "💔", "🥰", "❤️", "🖤"])
        XCTAssertEqual(EmojiPickerCatalog.search("HEART", in: items).map(\.character), ["😍", "😘", "💔", "🥰", "❤️", "🖤"])
    }

    func testPickerSearchHonorsLimitDeduplicatesAndExcludesComponent() {
        XCTAssertEqual(EmojiPickerCatalog.maximumSearchResults, 120)
        let duplicateResults = EmojiPickerCatalog.search("token", in: [
            pickerItem(character: "😀", name: "token one", shortNames: ["token_one"], category: "Objects", sortOrder: 1),
            pickerItem(character: "😀", name: "token duplicate", shortNames: ["token_duplicate"], category: "Objects", sortOrder: 2),
            pickerItem(character: "😁", name: "token two", shortNames: ["token_two"], category: "Objects", sortOrder: 3)
        ])
        XCTAssertEqual(duplicateResults.map(\.character), ["😀", "😁"])

        var items = (0..<130).map {
            pickerItem(character: "emoji-\($0)", name: "token \($0)", shortNames: ["token_\($0)"], category: "Objects", sortOrder: $0)
        }
        items.append(pickerItem(character: "emoji-0", name: "token duplicate", shortNames: ["token_duplicate"], category: "Objects", sortOrder: 0))
        items.append(pickerItem(character: "🏽", name: "token component", shortNames: ["token_component"], category: "Component", sortOrder: -1))
        let results = EmojiPickerCatalog.search("token", in: items)
        XCTAssertEqual(results.count, EmojiPickerCatalog.maximumSearchResults)
        XCTAssertEqual(Set(results.map(\.character)).count, results.count)
        XCTAssertFalse(results.contains { $0.category == "Component" })
        XCTAssertEqual(EmojiPickerCatalog.search("token", in: items, limit: 7).count, 7)
    }

    private func verifyReactionRequest(method: String, emoji: String, encodedEmoji: String) async throws {
        var requests = 0
        ReactionAPIURLProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.httpMethod, method)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Access-Token"), self.token)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(request.url?.absoluteString, "https://chat.example.test/prefix/api/v1/messages/42/reactions/\(encodedEmoji)")
            XCTAssertNil(request.url?.query)
            return (200, Data(Self.messageWithReactions.utf8))
        }

        let message: Message
        if method == "PUT" {
            message = try await client.addReaction(messageID: 42, emoji: emoji)
        } else if method == "DELETE" {
            message = try await client.removeReaction(messageID: 42, emoji: emoji)
        } else {
            XCTFail("Unsupported method")
            return
        }
        XCTAssertEqual(message.id, 42)
        XCTAssertEqual(message.reactions.first?.emoji, "👍")
        XCTAssertEqual(message.reactions.first?.count, 2)
        XCTAssertEqual(message.reactions.first?.profileIDs, ["A", "B"])
        XCTAssertEqual(requests, 1)
    }

    private func makeMessage(status: String = "active", reactions: [MessageReaction] = []) -> Message {
        Message(id: 42, status: status, publishedAt: Date(timeIntervalSince1970: 0),
                channel: Channel(id: "CHANNEL01", channelName: "general"),
                profile: Profile(id: "PROFILE01"), reactions: reactions)
    }

    private func pickerItem(character: String, name: String, shortNames: [String], category: String, sortOrder: Int) -> EmojiPickerItem {
        EmojiPickerItem(character: character, name: name, shortNames: shortNames, category: category, sortOrder: sortOrder)
    }

    private static let messageWithoutReactions = #"{"id":42,"published_at":"2026-09-22T10:05:00+09:00","channel":{"id":"CHANNEL01","channel_name":"general"},"profile":{"id":"PROFILE01"}}"#
    private static let messageWithReactions = #"{"id":42,"published_at":"2026-09-22T10:05:00+09:00","channel":{"id":"CHANNEL01","channel_name":"general"},"profile":{"id":"PROFILE01"},"reactions":[{"emoji":"👍","count":2,"profile_ids":["A","B"]}]}"#
    private static let reactionsWithProfiles = #"[{"emoji":"👍","count":2,"profile_ids":["A","B"],"profiles":[{"id":"A","screen_name":"alice"},{"id":"B","screen_name":"bob"}]},{"emoji":"❤️","count":1,"profile_ids":["B"],"profiles":[{"id":"B","screen_name":"bob"}]}]"#
}

private final class ReactionAPIURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
