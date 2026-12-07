import Foundation
import XCTest
import KokoroCore
@testable import KokoroWindowsState

private final class FakeService: WindowsChatService {
    var user = Profile(id: "USER01", displayName: "Tester")
    var channels = [
        Channel(id: "CHAN01", channelName: "general", membership: .init(id: "MEM01")),
        Channel(id: "CHAN02", channelName: "random", membership: .init(id: "MEM02"))
    ]
    var sendKeys: [String] = []
    var failSend = false
    var pendingSend: CheckedContinuation<Message, Error>?
    var suspendSend = false
    var pendingFetch: CheckedContinuation<[Message], Error>?
    var suspendFetch = false
    var fetchBefores: [Int?] = []
    var fetchResult: [Message]?
    var readIDs: [Int] = []
    var sentTexts: [String] = []
    var sentImageSignedIDs: [[String]] = []
    var searchCalls: [(String, String)] = []
    var searchResults: [Message] = []
    var suspendSearch = false
    var failSearch = false
    var pendingSearches: [CheckedContinuation<[Message], Error>] = []
    var fetchChannelsCount = 0
    var messageReactions: [Int: [MessageReaction]] = [:]
    var addedReactions: [(Int, String)] = []
    var removedReactions: [(Int, String)] = []
    var reactionResponse: Message?
    var failReactions = false
    var suspendReactions = false
    var pendingReactions: [CheckedContinuation<Message, Error>] = []
    var fetchedReactions: [Int: [MessageReaction]] = [:]
    var reactionFetchCalls: [Int] = []
    var failReactionFetch = false
    var suspendReactionFetch = false
    var pendingReactionFetches: [CheckedContinuation<[MessageReaction], Error>] = []
    func fetchProfile() async throws -> Profile { user }
    func fetchChannels() async throws -> [Channel] {
        fetchChannelsCount += 1
        return channels
    }
    func fetchMessages(channelID: String, before: Int?, after: Int?, limit: Int) async throws -> [Message] {
        fetchBefores.append(before)
        if suspendFetch { return try await withCheckedThrowingContinuation { pendingFetch = $0 } }
        if let result = fetchResult { return result }
        return [message(id: 1, channel: channelID, reactions: messageReactions[1] ?? [])]
    }
    func fetchUnreadCount(channelID: String, after: Int, excludingProfileID: String) async throws -> Int { 0 }
    func sendMessage(channelID: String, text: String, imageSignedIDs: [String], idempotentKey: String) async throws -> Message {
        sendKeys.append(idempotentKey)
        sentTexts.append(text)
        sentImageSignedIDs.append(imageSignedIDs)
        if failSend { throw APIError.invalidResponse }
        if suspendSend { return try await withCheckedThrowingContinuation { pendingSend = $0 } }
        return message(id: 2, channel: channelID, text: text)
    }
    func addReaction(messageID: Int, emoji: String) async throws -> Message {
        addedReactions.append((messageID, emoji))
        return try await performReaction(messageID: messageID)
    }
    func removeReaction(messageID: Int, emoji: String) async throws -> Message {
        removedReactions.append((messageID, emoji))
        return try await performReaction(messageID: messageID)
    }
    func reactions(messageID: Int) async throws -> [MessageReaction] {
        reactionFetchCalls.append(messageID)
        if failReactionFetch { throw APIError.invalidResponse }
        if suspendReactionFetch { return try await withCheckedThrowingContinuation { pendingReactionFetches.append($0) } }
        return fetchedReactions[messageID] ?? messageReactions[messageID] ?? []
    }
    private func performReaction(messageID: Int) async throws -> Message {
        if failReactions { throw APIError.invalidResponse }
        if suspendReactions { return try await withCheckedThrowingContinuation { pendingReactions.append($0) } }
        return reactionResponse ?? message(id: messageID)
    }
    func markRead(membershipID: String, messageID: Int) async throws -> Membership {
        readIDs.append(messageID)
        return Membership(channel: channels[0], details: .init(id: membershipID, latestReadMessageID: messageID))
    }
    func searchMessages(channelID: String, query: String) async throws -> [Message] {
        searchCalls.append((channelID, query))
        if failSearch { throw APIError.invalidResponse }
        if suspendSearch { return try await withCheckedThrowingContinuation { pendingSearches.append($0) } }
        return searchResults
    }
    func message(id: Int, channel: String = "CHAN01", text: String = "hello", reactions: [MessageReaction] = [], status: String = "active") -> Message {
        Message(id: id, status: status, rawContent: text, channel: channels.first { $0.id == channel }!, profile: user, reactions: reactions)
    }
}

private actor FakeImageService: WindowsImageService {
    var uploads: [(fileName: String, mimeType: String)] = []
    var suspendUpload = false
    var failUpload = false
    var pendingUploads: [(ImageUpload, CheckedContinuation<ImageUpload, Error>)] = []
    var uploadCount: Int { uploads.count }
    var pendingCount: Int { pendingUploads.count }
    func setSuspended(_ value: Bool) { suspendUpload = value }
    func setUploadFailure(_ value: Bool) { failUpload = value }
    func uploadImage(data: Data, fileName: String, mimeType: String) async throws -> ImageUpload {
        uploads.append((fileName, mimeType))
        if failUpload { throw APIError.server(status: 500, message: "Upload failed") }
        let result = Self.result(for: fileName)
        if suspendUpload { return try await withCheckedThrowingContinuation { pendingUploads.append((result, $0)) } }
        return result
    }
    func finishUpload(at index: Int = 0) {
        let (result, continuation) = pendingUploads.remove(at: index)
        continuation.resume(returning: result)
    }
    static func result(for fileName: String) -> ImageUpload {
        ImageUpload(signedID: "signed-" + fileName, contentType: "image/png", animated: false)
    }
}

@MainActor
private final class FakeRealtimeClient: WindowsRealtimeClient {
    var onEvent: ((RealtimeEvent) -> Void)?
    var onHTML: ((String) -> Void)?
    var onStateChange: ((RealtimeConnectionState) -> Void)?
    var resumeCalls: [(channelID: String, afterID: Int)] = []

    func connect(baseURL: URL, accessToken: String, channelIDs: [String]) {}
    func disconnect() {}
    func updateSubscriptions(channelIDs: [String]) {}

    func resumeMessages(channelID: String, afterID: Int) async throws {
        resumeCalls.append((channelID: channelID, afterID: afterID))
    }
}

/// Records what was in the store each time it was flushed: on Windows, unsynchronized writes never reach disk.
private final class SynchronizationRecordingDefaults: UserDefaults, @unchecked Sendable {
    private(set) var synchronizedSnapshots: [[String: Any]] = []

    override func synchronize() -> Bool {
        synchronizedSnapshots.append(dictionaryRepresentation())
        return super.synchronize()
    }
}

final class WindowsChatStoreTests: XCTestCase {
    private var defaultsSuites: [String] = []
    private var temporaryImages: [URL] = []

    override func tearDown() {
        for suite in defaultsSuites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        for url in temporaryImages { try? FileManager.default.removeItem(at: url) }
        super.tearDown()
    }

    private func isolatedDefaults() -> UserDefaults {
        let suite = "KokoroWindowsStateTests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func temporaryImage(fileExtension: String = "png") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kokoro-test-\(UUID().uuidString).\(fileExtension)")
        try Data([137, 80, 78, 71, 13, 10, 26, 10]).write(to: url)
        temporaryImages.append(url)
        return url
    }

    @MainActor
    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<3000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Timed out waiting for asynchronous state")
    }

    private func event(_ message: Message, name: String = "message_created") throws -> RealtimeEvent {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return RealtimeEvent(name: name, payload: try encoder.encode(message))
    }

    private func reactionEvent(_ message: Message, name: String = "reaction_added") throws -> RealtimeEvent {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return RealtimeEvent(name: name, payload: try encoder.encode(["message": message]))
    }

    @MainActor
    private func connected(_ service: FakeService, defaults: UserDefaults? = nil,
                           imageService: any WindowsImageService = FakeImageService()) async -> WindowsChatStore {
        let store = WindowsChatStore(usesRealtime: false, defaults: defaults ?? isolatedDefaults(), imageService: imageService,
                                     makeClient: { _, _ in service })
        let success = await store.signIn(server: "http://localhost:8765", token: "test-token")
        XCTAssertTrue(success)
        return store
    }

    @MainActor
    func testUpdateShutdownGuardIncludesInactiveChannelDraftsAndAttachments() async throws {
        let service = FakeService(), images = FakeImageService()
        let store = WindowsChatStore(usesRealtime: false, defaults: isolatedDefaults(), imageService: images,
            makeClient: { _, _ in service })
        await store.signIn(server: "https://kokoro.io", token: "test")
        XCTAssertFalse(store.hasUnsavedComposition)
        store.draft = "not sent"
        await store.selectChannel("CHAN02")
        XCTAssertTrue(store.hasUnsavedComposition)
        await store.selectChannel("CHAN01")
        store.draft = " \n "
        XCTAssertFalse(store.hasUnsavedComposition)
        store.addImages([try temporaryImage()])
        await store.selectChannel("CHAN02")
        XCTAssertTrue(store.hasUnsavedComposition)
        store.signOut()
        XCTAssertFalse(store.hasUnsavedComposition)
    }

    @MainActor
    func testUpdateShutdownGuardRemainsActiveDuringSendWithoutCurrentDraft() async {
        let service = FakeService(), store = await connected(service)
        service.suspendSend = true
        store.draft = "in flight"
        let sending = Task { await store.send() }
        await waitUntil { service.pendingSend != nil }
        store.draft = ""
        XCTAssertTrue(store.hasUnsavedComposition)
        service.pendingSend?.resume(returning: service.message(id: 2))
        await sending.value
        XCTAssertFalse(store.hasUnsavedComposition)
    }

    @MainActor
    func testChannelDraftsAndSignOut() async {
        let store = await connected(FakeService())
        store.draft = "first"
        await store.selectChannel("CHAN02")
        XCTAssertEqual(store.draft, "")
        store.draft = "second"
        await store.selectChannel("CHAN01")
        XCTAssertEqual(store.draft, "first")
        store.signOut()
        XCTAssertNil(store.profile)
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertEqual(store.draft, "")
    }

    @MainActor
    func testFailedSendKeepsDraftAndReusesIdempotencyKey() async {
        let service = FakeService(), store = await connected(service)
        store.draft = "retry me"; service.failSend = true
        await store.send()
        XCTAssertEqual(store.draft, "retry me")
        service.failSend = false
        await store.send()
        XCTAssertEqual(service.sendKeys.count, 2)
        XCTAssertEqual(service.sendKeys.first, service.sendKeys.last)
        XCTAssertEqual(store.draft, "")
        XCTAssertEqual(store.messages.count, 2)
    }

    @MainActor
    func testSendResponseDoesNotCrossChannelOrEraseNewDraft() async {
        let service = FakeService(), store = await connected(service)
        service.suspendSend = true; store.draft = "in flight"
        let sending = Task { await store.send() }
        while service.pendingSend == nil { await Task.yield() }
        store.draft = "new draft"
        await store.selectChannel("CHAN02")
        service.pendingSend?.resume(returning: service.message(id: 2))
        await sending.value
        XCTAssertTrue(store.messages.allSatisfy { $0.channel.id == "CHAN02" })
        await store.selectChannel("CHAN01")
        XCTAssertEqual(store.draft, "new draft")
    }

    @MainActor
    func testSignOutDiscardsSuspendedResponse() async {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.selectChannel("CHAN02") }
        while service.pendingFetch == nil { await Task.yield() }
        store.signOut()
        service.pendingFetch?.resume(returning: [service.message(id: 3, channel: "CHAN02")])
        await loading.value
        XCTAssertTrue(store.messages.isEmpty)
        XCTAssertNil(store.selectedChannelID)
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testReadCursorRequiresActiveWindowAndTimelineBottom() async {
        let service = FakeService(), store = await connected(service)
        store.isActive = false
        await store.markRead()
        store.isActive = true; store.isAtBottom = false
        await store.markRead()
        XCTAssertTrue(service.readIDs.isEmpty)
        store.isAtBottom = true
        await store.markRead()
        await store.markRead()
        XCTAssertEqual(service.readIDs, [1])
    }

    @MainActor
    func testRealtimeUpdateWinsOverAnOlderHTTPResponse() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        while service.pendingFetch == nil { await Task.yield() }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let updated = service.message(id: 1, text: "updated over websocket")
        store.receive(RealtimeEvent(name: "message_updated", payload: try encoder.encode(updated)))
        service.pendingFetch?.resume(returning: [service.message(id: 1, text: "stale HTTP")])
        await loading.value
        XCTAssertEqual(store.messages.first?.rawContent, "updated over websocket")
        XCTAssertEqual(store.messages.count, 1)
    }

    @MainActor
    func testToggleReactionAddsAndAppliesReturnedMessage() async {
        let service = FakeService(), store = await connected(service)
        var changeCount = 0
        store.onChange = { changeCount += 1 }
        var updated = service.message(id: 1)
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.reactionResponse = updated
        await store.toggleReaction("👍", on: store.messages[0])
        XCTAssertEqual(service.addedReactions.count, 1)
        XCTAssertEqual(service.addedReactions.first?.0, 1)
        XCTAssertEqual(service.addedReactions.first?.1, "👍")
        XCTAssertTrue(service.removedReactions.isEmpty)
        XCTAssertEqual(store.messages.first?.reactions, updated.reactions)
        XCTAssertGreaterThan(changeCount, 0)
    }

    @MainActor
    func testToggleReactionRemovesWhenCurrentProfileAlreadyReacted() async {
        let service = FakeService()
        service.messageReactions[1] = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        let store = await connected(service)
        service.reactionResponse = service.message(id: 1)
        await store.toggleReaction("👍", on: store.messages[0])
        XCTAssertEqual(service.removedReactions.count, 1)
        XCTAssertEqual(service.removedReactions.first?.0, 1)
        XCTAssertEqual(service.removedReactions.first?.1, "👍")
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertTrue(store.messages.first?.reactions.isEmpty == true)
    }

    @MainActor
    func testToggleReactionUsesFreshestStoredMessage() async throws {
        let service = FakeService(), store = await connected(service)
        let stale = store.messages[0]
        let current = service.message(id: 1, reactions: [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])])
        store.receive(try event(current, name: "message_updated"))
        service.reactionResponse = service.message(id: 1)
        await store.toggleReaction("👍", on: stale)
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertEqual(service.removedReactions.count, 1)
    }

    @MainActor
    func testToggleReactionUsesSearchResultWhenMessageIsNotInTimeline() async {
        let service = FakeService(), store = await connected(service)
        service.searchResults = [service.message(id: 50, reactions: [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])])]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        service.reactionResponse = service.message(id: 50)
        await store.toggleReaction("👍", on: store.searchResults![0])
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertEqual(service.removedReactions.count, 1)
    }

    @MainActor
    func testToggleReactionIgnoresDuplicateWhileInFlight() async {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let message = store.messages[0]
        let first = Task { await store.toggleReaction("👍", on: message) }
        await waitUntil { service.pendingReactions.count == 1 }
        let second = Task { await store.toggleReaction("👍", on: message) }
        await second.value
        XCTAssertEqual(service.addedReactions.count, 1)
        var updated = service.message(id: 1)
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: updated)
        await first.value
        XCTAssertEqual(service.addedReactions.count, 1)
        XCTAssertEqual(store.messages.first?.reactions, updated.reactions)
        service.suspendReactions = false
        service.reactionResponse = service.message(id: 1)
        await store.toggleReaction("👍", on: store.messages[0])
        XCTAssertEqual(service.removedReactions.count, 1)
    }

    @MainActor
    func testReactionKindLimitBlocksNewEmoji() async {
        let service = FakeService()
        let emojis = ["👍", "👎", "😀", "😃", "😄", "😁", "😆", "😅", "😂", "🙂",
                      "😉", "😊", "😍", "😘", "😜", "🤪", "😎", "🤔", "😴", "🥳"]
        XCTAssertEqual(emojis.count, ReactionRules.maximumKinds)
        service.messageReactions[1] = emojis.map { MessageReaction(emoji: $0, count: 1, profileIDs: []) }
        let store = await connected(service)
        await store.addReaction("❤️", to: store.messages[0])
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertTrue(service.removedReactions.isEmpty)
        XCTAssertEqual(store.error, "リアクションは1つのメッセージにつき20種類までです")
    }

    @MainActor
    func testAddReactionAlwaysPutsExistingEmojiEvenAtKindLimit() async {
        let service = FakeService()
        let emojis = ["👍", "👎", "😀", "😃", "😄", "😁", "😆", "😅", "😂", "🙂",
                      "😉", "😊", "😍", "😘", "😜", "🤪", "😎", "🤔", "😴", "🥳"]
        XCTAssertEqual(emojis.count, ReactionRules.maximumKinds)
        let reactions = emojis.map { MessageReaction(emoji: $0, count: 1, profileIDs: $0 == "👍" ? ["USER01"] : [String]()) }
        service.messageReactions[1] = reactions
        let store = await connected(service)
        service.reactionResponse = service.message(id: 1, reactions: reactions)
        await store.addReaction("👍", to: store.messages[0])
        XCTAssertEqual(service.addedReactions.count, 1)
        XCTAssertEqual(service.addedReactions.first?.1, "👍")
        XCTAssertTrue(service.removedReactions.isEmpty)
        XCTAssertNil(store.error)
    }

    @MainActor
    func testReactionServiceErrorIsShownAndLeavesMessagesUnchanged() async {
        let service = FakeService(), store = await connected(service)
        let before = store.messages
        service.failReactions = true
        await store.toggleReaction("👍", on: store.messages[0])
        XCTAssertEqual(store.messages, before)
        XCTAssertTrue(store.error?.hasPrefix("リアクションを更新できませんでした: ") == true)
    }

    @MainActor
    func testDeletedMessageReactionIsIgnored() async throws {
        let service = FakeService(), store = await connected(service)
        let deleted = service.message(id: 1, status: "deleted")
        store.receive(try event(deleted, name: "message_updated"))
        await store.toggleReaction("👍", on: deleted)
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertTrue(service.removedReactions.isEmpty)
    }

    @MainActor
    func testReactionResponseDoesNotRestoreMessageDeletedWhileRequestIsSuspended() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let message = store.messages[0]
        let toggling = Task { await store.toggleReaction("👍", on: message) }
        await waitUntil { service.pendingReactions.count == 1 }
        store.receive(try event(service.message(id: 1, status: "deleted"), name: "message_updated"))
        XCTAssertTrue(store.messages.first?.isDeleted == true)
        var response = service.message(id: 1)
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertTrue(store.messages.first?.isDeleted == true)
        XCTAssertTrue(store.messages.first?.reactions.isEmpty == true)
        XCTAssertTrue(service.reactionFetchCalls.isEmpty)
    }

    @MainActor
    func testReactionResponseDoesNotRestoreMessageDeletedByRacingHistoryPage() async throws {
        let service = FakeService()
        service.fetchResult = (101...150).map { service.message(id: $0) }
        let store = await connected(service)
        service.searchResults = [service.message(id: 42)]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        service.suspendReactions = true
        let toggling = Task { await store.toggleReaction("👍", on: store.searchResults![0]) }
        await waitUntil { service.pendingReactions.count == 1 }
        store.closeSearch()
        service.suspendFetch = true
        let loading = Task { await store.loadMessages(older: true) }
        await waitUntil { service.pendingFetch != nil }
        service.pendingFetch?.resume(returning: [service.message(id: 42, status: "deleted")])
        await loading.value
        XCTAssertTrue(store.messages.first { $0.id == 42 }?.isDeleted == true)
        var response = service.message(id: 42)
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        let row = store.messages.first { $0.id == 42 }
        XCTAssertTrue(row?.isDeleted == true)
        XCTAssertTrue(row?.reactions.isEmpty == true)
        XCTAssertTrue(service.reactionFetchCalls.isEmpty)
    }

    @MainActor
    func testReactionConflictRefetchesAndPatchesOnlyReactions() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let message = store.messages[0]
        let toggling = Task { await store.toggleReaction("👍", on: message) }
        await waitUntil { service.pendingReactions.count == 1 }
        var realtime = service.message(id: 1, text: "realtime edit")
        realtime.reactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        store.receive(try event(realtime, name: "message_updated"))
        let fetched = [MessageReaction(emoji: "👍", count: 2, profileIDs: ["OTHER", "USER01"])]
        service.fetchedReactions[1] = fetched
        var response = service.message(id: 1, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [1])
        XCTAssertEqual(store.messages.first?.rawContent, "realtime edit")
        XCTAssertEqual(store.messages.first?.reactions, fetched)
    }

    @MainActor
    func testHistoryReplacementTriggersReactionConflictRecovery() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let toggling = Task { await store.toggleReaction("👍", on: store.messages[0]) }
        await waitUntil { service.pendingReactions.count == 1 }
        service.fetchResult = [service.message(id: 1, text: "history edit")]
        await store.loadMessages()
        XCTAssertEqual(store.messages.first?.rawContent, "history edit")
        let recovered = [MessageReaction(emoji: "👍", count: 2, profileIDs: ["OTHER", "USER01"])]
        service.fetchedReactions[1] = recovered
        var response = service.message(id: 1, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [1])
        XCTAssertEqual(store.messages.first?.rawContent, "history edit")
        XCTAssertEqual(store.messages.first?.reactions, recovered)
    }

    @MainActor
    func testReactionConflictFetchFailureIsSilentAndKeepsNewestMessage() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let message = store.messages[0]
        let toggling = Task { await store.toggleReaction("👍", on: message) }
        await waitUntil { service.pendingReactions.count == 1 }
        var realtime = service.message(id: 1, text: "realtime edit")
        realtime.reactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        store.receive(try event(realtime, name: "message_updated"))
        let expected = store.messages
        service.failReactionFetch = true
        var response = service.message(id: 1, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [1])
        XCTAssertEqual(store.messages, expected)
        XCTAssertNil(store.error)
    }

    @MainActor
    func testReactionConflictFetchIsDiscardedWhenRealtimeUpdateArrivesDuringFetch() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let message = store.messages[0]
        let toggling = Task { await store.toggleReaction("👍", on: message) }
        await waitUntil { service.pendingReactions.count == 1 }
        var realtime = service.message(id: 1, text: "realtime edit")
        realtime.reactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        store.receive(try event(realtime, name: "message_updated"))
        service.suspendReactionFetch = true
        var response = service.message(id: 1, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await waitUntil { service.pendingReactionFetches.count == 1 }
        let newerReactions = [MessageReaction(emoji: "🎉", count: 2, profileIDs: ["OTHER", "USER01"])]
        var newerRealtime = service.message(id: 1, text: "newer realtime reactions")
        newerRealtime.reactions = newerReactions
        store.receive(try reactionEvent(newerRealtime))
        let staleReactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactionFetches[0].resume(returning: staleReactions)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [1])
        XCTAssertEqual(store.messages.first?.rawContent, "newer realtime reactions")
        XCTAssertEqual(store.messages.first?.reactions, newerReactions)
    }

    @MainActor
    func testToggleReactionUsesDisplayedSearchResult() async {
        let service = FakeService(), store = await connected(service)
        service.searchResults = [service.message(id: 1, reactions: [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])])]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        service.reactionResponse = service.message(id: 1)
        await store.toggleReaction("👍", on: store.searchResults![0])
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertEqual(service.removedReactions.count, 1)
        XCTAssertEqual(service.removedReactions.first?.0, 1)
        XCTAssertEqual(service.removedReactions.first?.1, "👍")
        XCTAssertTrue(service.reactionFetchCalls.isEmpty)
    }

    @MainActor
    func testToggleReactionPrefersSearchResultOverOlderTimelineCopy() async throws {
        let service = FakeService(), store = await connected(service)
        let current = service.message(id: 1, text: "realtime edit")
        store.receive(try event(current, name: "message_updated"))
        service.searchResults = [service.message(id: 1, reactions: [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])])]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        service.reactionResponse = service.message(id: 1, text: "realtime edit")
        await store.toggleReaction("👍", on: store.messages[0])
        XCTAssertTrue(service.addedReactions.isEmpty)
        XCTAssertEqual(service.removedReactions.count, 1)
        XCTAssertEqual(service.removedReactions.first?.0, 1)
        XCTAssertEqual(service.removedReactions.first?.1, "👍")
        XCTAssertTrue(service.reactionFetchCalls.isEmpty)
    }

    @MainActor
    func testReactionToOlderSearchResultDoesNotInsertItOrMoveHistoryCursor() async {
        let service = FakeService()
        service.fetchResult = (101...150).map { service.message(id: $0) }
        let store = await connected(service)
        XCTAssertEqual(store.messages.map(\.id), Array(101...150))
        service.searchResults = [service.message(id: 42)]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        let reaction = MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])
        var response = service.message(id: 42)
        response.reactions = [reaction]
        service.reactionResponse = response
        await store.toggleReaction("👍", on: store.searchResults![0])
        XCTAssertEqual(service.addedReactions.count, 1)
        XCTAssertEqual(store.messages.map(\.id), Array(101...150))
        XCTAssertEqual(store.searchResults?.first(where: { $0.id == 42 })?.reactions, [reaction])
        service.fetchResult = []
        await store.loadMessages(older: true)
        XCTAssertEqual(service.fetchBefores.count, 2)
        XCTAssertNil(service.fetchBefores[0])
        XCTAssertEqual(service.fetchBefores[1], 101)
    }

    @MainActor
    func testRealtimeMessageUpdateDoesNotInsertUnloadedMessageButCreationDoes() async throws {
        let service = FakeService(), store = await connected(service)
        store.receive(try event(service.message(id: 2, text: "updated offline"), name: "message_updated"))
        XCTAssertEqual(store.messages.map(\.id), [1])
        store.receive(try event(service.message(id: 3, text: "created"), name: "message_created"))
        XCTAssertEqual(store.messages.map(\.id), [1, 3])
    }

    @MainActor
    func testRealtimeReactionEventUpdatesMessagesAndSearchResults() async throws {
        let service = FakeService(), store = await connected(service)
        service.searchResults = [service.message(id: 1)]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        XCTAssertEqual(store.searchResults?.map(\.id), [1])
        var updated = service.message(id: 1, text: "reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        store.receive(try reactionEvent(updated))
        XCTAssertEqual(store.messages.first(where: { $0.id == 1 })?.reactions, updated.reactions)
        XCTAssertEqual(store.searchResults?.first(where: { $0.id == 1 })?.reactions, updated.reactions)
    }

    @MainActor
    func testRealtimeReactionRemovedEventUpdatesMessageReactions() async throws {
        let service = FakeService()
        service.messageReactions[1] = [MessageReaction(emoji: "😍", count: 2, profileIDs: ["USER01", "OTHER"])]
        let store = await connected(service)
        XCTAssertEqual(store.messages.first(where: { $0.id == 1 })?.reactions,
                       [MessageReaction(emoji: "😍", count: 2, profileIDs: ["USER01", "OTHER"])])
        var changeCount = 0
        store.onChange = { changeCount += 1 }
        service.fetchChannelsCount = 0
        var updated = service.message(id: 1)
        updated.reactions = [MessageReaction(emoji: "😍", count: 1, profileIDs: ["OTHER"])]
        store.receive(try reactionEvent(updated, name: "reaction_removed"))
        XCTAssertEqual(store.messages.first(where: { $0.id == 1 })?.reactions, updated.reactions)
        XCTAssertGreaterThan(changeCount, 0)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.fetchChannelsCount, 0)
    }

    @MainActor
    func testReactionEventWithoutMessageIsIgnored() async {
        let service = FakeService(), store = await connected(service)
        service.fetchChannelsCount = 0
        let before = store.messages
        store.receive(RealtimeEvent(name: "reaction_added", payload: Data("{}".utf8)))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(service.fetchChannelsCount, 0)
        XCTAssertEqual(store.messages, before)
    }

    @MainActor
    func testReactionResponseWinsOverStaleRESTPage() async {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        while service.pendingFetch == nil { await Task.yield() }
        var updated = service.message(id: 1, text: "reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.reactionResponse = updated
        await store.toggleReaction("👍", on: store.messages[0])
        service.pendingFetch?.resume(returning: [service.message(id: 1, text: "stale HTTP")])
        await loading.value
        XCTAssertEqual(store.messages.count, 1)
        XCTAssertEqual(store.messages.first?.rawContent, "reaction update")
        XCTAssertEqual(store.messages.first?.reactions, updated.reactions)
    }

    @MainActor
    func testRealtimeReactionEventWinsOverStaleRESTPage() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        while service.pendingFetch == nil { await Task.yield() }
        var updated = service.message(id: 1, text: "realtime reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        store.receive(try reactionEvent(updated))
        service.pendingFetch?.resume(returning: [service.message(id: 1, text: "stale HTTP")])
        await loading.value
        XCTAssertEqual(store.messages.count, 1)
        XCTAssertEqual(store.messages.first?.rawContent, "realtime reaction update")
        XCTAssertEqual(store.messages.first?.reactions, updated.reactions)
    }

    @MainActor
    func testRealtimeUpdateForUnloadedMessageWinsOverRacingHistoryPageWithoutInserting() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        await waitUntil { service.pendingFetch != nil }
        var updated = service.message(id: 10, text: "realtime reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        store.receive(try reactionEvent(updated))
        XCTAssertEqual(store.messages.map(\.id), [1])
        service.pendingFetch?.resume(returning: [service.message(id: 10, text: "stale REST")])
        await loading.value
        let merged = store.messages.first { $0.id == 10 }
        XCTAssertEqual(merged?.rawContent, "realtime reaction update")
        XCTAssertEqual(merged?.reactions, updated.reactions)
    }

    @MainActor
    func testDeletedRealtimeUpdateForUnloadedMessageDropsRacingHistoryRowWithoutInserting() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        await waitUntil { service.pendingFetch != nil }
        store.receive(try event(service.message(id: 10, status: "deleted"), name: "message_updated"))
        XCTAssertEqual(store.messages.map(\.id), [1])
        service.pendingFetch?.resume(returning: [service.message(id: 10, text: "stale REST")])
        await loading.value
        XCTAssertNil(store.messages.first { $0.id == 10 })
        XCTAssertEqual(store.messages.map(\.id), [1])
    }

    @MainActor
    func testDeferredDeletionBeforeHistoryRequestDropsReturnedRow() async throws {
        let service = FakeService()
        service.fetchResult = [service.message(id: 101)]
        let store = await connected(service)
        XCTAssertEqual(store.messages.map(\.id), [101])
        store.receive(try event(service.message(id: 10, status: "deleted"), name: "message_updated"))
        XCTAssertEqual(store.messages.map(\.id), [101])
        service.fetchResult = [service.message(id: 10, text: "stale REST")]
        await store.loadMessages(older: true)
        XCTAssertNil(store.messages.first { $0.id == 10 })
        XCTAssertEqual(store.messages.map(\.id), [101])
    }

    @MainActor
    func testRealtimeReactionUpdateForSearchOnlyMessageWinsOverRacingSearchResponse() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendSearch = true
        store.openSearch()
        store.searchQuery = "hello"
        let search = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 1 }
        var updated = service.message(id: 50, text: "realtime reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        store.receive(try reactionEvent(updated))
        XCTAssertEqual(store.searchResults, [])
        service.pendingSearches[0].resume(returning: [service.message(id: 50, text: "stale search result")])
        await search.value
        let result = store.searchResults?.first { $0.id == 50 }
        XCTAssertEqual(result?.rawContent, "realtime reaction update")
        XCTAssertEqual(result?.reactions, updated.reactions)
    }

    @MainActor
    func testSearchDoesNotConsumeDeferredUpdateNeededByPendingHistoryPage() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        await waitUntil { service.pendingFetch != nil }
        service.suspendSearch = true
        store.openSearch()
        store.searchQuery = "hello"
        let search = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 1 }
        var updated = service.message(id: 10, text: "realtime reaction update")
        updated.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        store.receive(try reactionEvent(updated))
        service.pendingSearches[0].resume(returning: [service.message(id: 10, text: "stale search result")])
        await search.value
        let result = store.searchResults?.first { $0.id == 10 }
        XCTAssertEqual(result?.rawContent, "realtime reaction update")
        XCTAssertEqual(result?.reactions, updated.reactions)
        store.closeSearch()
        service.pendingFetch?.resume(returning: [service.message(id: 10, text: "stale history row")])
        await loading.value
        let merged = store.messages.first { $0.id == 10 }
        XCTAssertEqual(merged?.rawContent, "realtime reaction update")
        XCTAssertEqual(merged?.reactions, updated.reactions)
    }

    @MainActor
    func testReactionConflictRecoveryPatchesDeferredCopyForPendingHistoryPage() async throws {
        let service = FakeService(), store = await connected(service)
        var first = service.message(id: 10, text: "first realtime edit")
        first.reactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        store.receive(try event(first, name: "message_updated"))
        service.suspendReactions = true
        let toggling = Task { await store.toggleReaction("👍", on: service.message(id: 10)) }
        await waitUntil { service.pendingReactions.count == 1 }
        var newer = service.message(id: 10, text: "newer realtime edit")
        newer.reactions = first.reactions
        store.receive(try event(newer, name: "message_updated"))
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        await waitUntil { service.pendingFetch != nil }
        let fetched = [MessageReaction(emoji: "👍", count: 2, profileIDs: ["OTHER", "USER01"])]
        service.fetchedReactions[10] = fetched
        var response = service.message(id: 10, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [10])
        XCTAssertFalse(store.messages.contains { $0.id == 10 })
        service.pendingFetch?.resume(returning: [service.message(id: 10, text: "stale REST")])
        await loading.value
        let merged = store.messages.first { $0.id == 10 }
        XCTAssertEqual(merged?.rawContent, "newer realtime edit")
        XCTAssertEqual(merged?.reactions, fetched)
    }

    @MainActor
    func testDeferredUpdatesAreCappedAtTwoHundredEntries() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendFetch = true
        let loading = Task { await store.loadMessages() }
        await waitUntil { service.pendingFetch != nil }
        for id in 100...300 {
            store.receive(try event(service.message(id: id, text: "updated \(id)"), name: "message_updated"))
        }
        XCTAssertEqual(store.messages.map(\.id), [1])
        let staleRows = (100...300).map { service.message(id: $0, text: "stale \($0)") }
        service.pendingFetch?.resume(returning: staleRows)
        await loading.value
        XCTAssertEqual(store.messages.first { $0.id == 100 }?.rawContent, "stale 100")
        XCTAssertEqual(store.messages.first { $0.id == 101 }?.rawContent, "updated 101")
        XCTAssertEqual(store.messages.first { $0.id == 300 }?.rawContent, "updated 300")
    }

    @MainActor
    func testReactionConflictPatchesTimelineAndSearchCopiesIndependently() async throws {
        let service = FakeService(), store = await connected(service)
        service.suspendReactions = true
        let toggling = Task { await store.toggleReaction("👍", on: store.messages[0]) }
        await waitUntil { service.pendingReactions.count == 1 }
        var realtime = service.message(id: 1, text: "timeline realtime edit")
        realtime.reactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        store.receive(try event(realtime, name: "message_updated"))
        service.searchResults = [service.message(id: 1, text: "search copy")]
        store.openSearch()
        store.searchQuery = "hello"
        await store.searchSelectedChannel()
        XCTAssertEqual(store.messages.first?.rawContent, "timeline realtime edit")
        XCTAssertEqual(store.searchResults?.first?.rawContent, "search copy")
        let fetched = [MessageReaction(emoji: "👍", count: 2, profileIDs: ["OTHER", "USER01"])]
        service.fetchedReactions[1] = fetched
        var response = service.message(id: 1, text: "stale reaction response")
        response.reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: response)
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [1])
        XCTAssertEqual(store.messages.first?.rawContent, "timeline realtime edit")
        XCTAssertEqual(store.searchResults?.first?.rawContent, "search copy")
        XCTAssertEqual(store.messages.first?.reactions, fetched)
        XCTAssertEqual(store.searchResults?.first?.reactions, fetched)
    }

    @MainActor
    func testReactionConflictRecoveryKeepsResolvedImageFallback() async throws {
        let service = FakeService()
        let realtime = FakeRealtimeClient()
        let publishedAt = Date(timeIntervalSince1970: 1_700_000_000)
        func imageMessage(reactions: [MessageReaction] = []) -> Message {
            var message = service.message(id: 2, reactions: reactions)
            message.idempotentKey = "stable-image-message"
            message.publishedAt = publishedAt
            message.embedContents = [EmbedContent(position: 0, data: EmbedData(type: "UploadedImage"))]
            return message
        }
        service.fetchResult = [imageMessage()]
        let store = WindowsChatStore(usesRealtime: true, defaults: isolatedDefaults(), imageService: FakeImageService(),
                                     realtime: realtime, makeClient: { _, _ in service })
        let signedIn = await store.signIn(server: "http://localhost:8765", token: "test-token")
        XCTAssertTrue(signedIn)
        await waitUntil { await realtime.resumeCalls.count == 1 }
        let html = """
        <turbo-stream action="append" target="messages"><template>
        <div class="talk not-continued" id="message_2" data-channel-hashid="CHAN01">
          <div class="message"><div><div id="message_2_content">
            <div class="filtered-text">hello</div>
            <div class="embed-contents"><div class="embed-uploaded-images">
              <a class="embed-uploaded-image-link" href="/full.png"><img class="embed-uploaded-image" src="/thumb.png"/></a>
            </div></div>
          </div></div></div>
        </div>
        </template></turbo-stream>
        """
        realtime.onHTML?(html)
        XCTAssertEqual(store.displayedMessages.first?.embedContents.first?.data?.thumbnailURL?.absoluteString,
                       "http://localhost:8765/thumb.png")
        service.suspendReactions = true
        let toggling = Task { await store.toggleReaction("👍", on: store.messages[0]) }
        await waitUntil { service.pendingReactions.count == 1 }
        let realtimeReactions = [MessageReaction(emoji: "👀", count: 1, profileIDs: ["OTHER"])]
        realtime.onEvent?(try reactionEvent(imageMessage(reactions: realtimeReactions)))
        let fetched = [MessageReaction(emoji: "👍", count: 2, profileIDs: ["OTHER", "USER01"])]
        service.fetchedReactions[2] = fetched
        let responseReactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        service.pendingReactions[0].resume(returning: imageMessage(reactions: responseReactions))
        await toggling.value
        XCTAssertEqual(service.reactionFetchCalls, [2])
        XCTAssertEqual(store.messages.first?.reactions, fetched)
        XCTAssertEqual(store.displayedMessages.first?.embedContents.first?.data?.thumbnailURL?.absoluteString,
                       "http://localhost:8765/thumb.png")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(realtime.resumeCalls.count, 1)
    }

    @MainActor
    func testReactionEventChannelMetadataKeepsResolvedImageFallback() async throws {
        let service = FakeService()
        let realtime = FakeRealtimeClient()
        let publishedAt = Date(timeIntervalSince1970: 1_700_000_000)
        func imageMessage(reactions: [MessageReaction] = []) -> Message {
            var message = service.message(id: 2, reactions: reactions)
            message.idempotentKey = "stable-image-message"
            message.publishedAt = publishedAt
            message.embedContents = [EmbedContent(position: 0, data: EmbedData(type: "UploadedImage"))]
            return message
        }
        service.fetchResult = [imageMessage()]
        let store = WindowsChatStore(usesRealtime: true, defaults: isolatedDefaults(), imageService: FakeImageService(),
                                     realtime: realtime, makeClient: { _, _ in service })
        let signedIn = await store.signIn(server: "http://localhost:8765", token: "test-token")
        XCTAssertTrue(signedIn)
        await waitUntil { await realtime.resumeCalls.count == 1 }
        let html = """
        <turbo-stream action="append" target="messages"><template>
        <div class="talk not-continued" id="message_2" data-channel-hashid="CHAN01">
          <div class="message"><div><div id="message_2_content">
            <div class="filtered-text">hello</div>
            <div class="embed-contents"><div class="embed-uploaded-images">
              <a class="embed-uploaded-image-link" href="/full.png"><img class="embed-uploaded-image" src="/thumb.png"/></a>
            </div></div>
          </div></div></div>
        </div>
        </template></turbo-stream>
        """
        realtime.onHTML?(html)
        XCTAssertEqual(store.displayedMessages.first?.embedContents.first?.data?.thumbnailURL?.absoluteString,
                       "http://localhost:8765/thumb.png")
        let reactions = [MessageReaction(emoji: "👍", count: 1, profileIDs: ["USER01"])]
        var updated = imageMessage(reactions: reactions)
        updated.channel.latestMessageID = 99
        updated.channel.messagesCount = 42
        realtime.onEvent?(try reactionEvent(updated))
        XCTAssertEqual(store.messages.first?.reactions, reactions)
        XCTAssertEqual(store.displayedMessages.first?.embedContents.first?.data?.thumbnailURL?.absoluteString,
                       "http://localhost:8765/thumb.png")
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(realtime.resumeCalls.count, 1)
    }

    @MainActor
    func testPinsPersistPerServerAndProfileAndSectionsKeepChannelKinds() async {
        let service = FakeService(), defaults = isolatedDefaults()
        service.channels.append(Channel(id: "PRIVATE", channelName: "secret", kind: "private_channel", membership: .init(id: "MEM03")))
        service.channels.append(Channel(id: "DIRECT", channelName: "friend", kind: "direct_message", membership: .init(id: "MEM04")))
        let store = await connected(service, defaults: defaults)
        store.togglePin("PRIVATE"); store.togglePin("UNKNOWN")
        XCTAssertEqual(store.pinnedChannelIDs, ["PRIVATE"])
        XCTAssertEqual(store.channelSections.map(\.title), ["ピン留め", "チャンネル", "プライベート", "ダイレクトメッセージ"])
        XCTAssertEqual(store.channelSections[0].channels.map(\.id), ["PRIVATE"])
        XCTAssertEqual(store.channelSections[1].channels.map(\.id), ["CHAN01", "CHAN02"])
        XCTAssertEqual(store.channelSections[2].channels.map(\.id), ["PRIVATE"])
        XCTAssertEqual(store.channelSections[3].channels.map(\.id), ["DIRECT"])
        store.signOut()
        XCTAssertTrue(store.pinnedChannelIDs.isEmpty)
        _ = await store.signIn(server: "http://localhost:8765", token: "test-token")
        XCTAssertTrue(store.isPinned("PRIVATE"))
        _ = await store.signIn(server: "http://localhost:9999", token: "test-token")
        XCTAssertTrue(store.pinnedChannelIDs.isEmpty)
        service.user = Profile(id: "USER02")
        _ = await store.signIn(server: "http://localhost:8765", token: "test-token")
        XCTAssertTrue(store.pinnedChannelIDs.isEmpty)
    }

    @MainActor
    func testPinAndNotificationChangesAreFlushedToPersistentStorage() async throws {
        let suite = "KokoroWindowsStateTests.\(UUID().uuidString)"
        defaultsSuites.append(suite)
        let defaults = try XCTUnwrap(SynchronizationRecordingDefaults(suiteName: suite))
        let store = await connected(FakeService(), defaults: defaults)
        let pinsKey = "windows.pinnedChannels.http://localhost:8765.USER01"

        store.togglePin("CHAN02")
        XCTAssertEqual(defaults.synchronizedSnapshots.last?[pinsKey] as? [String], ["CHAN02"])
        store.togglePin("CHAN01")
        XCTAssertEqual(defaults.synchronizedSnapshots.last?[pinsKey] as? [String], ["CHAN01", "CHAN02"])
        store.togglePin("CHAN02")
        XCTAssertEqual(defaults.synchronizedSnapshots.last?[pinsKey] as? [String], ["CHAN01"])

        store.notificationsEnabled = false
        XCTAssertEqual(defaults.synchronizedSnapshots.last?["windows.notifications.enabled"] as? Bool, false)
        store.notificationTarget = .allMessages
        XCTAssertEqual(defaults.synchronizedSnapshots.last?["windows.notifications.target"] as? String,
                       DesktopNotificationTarget.allMessages.rawValue)
        store.notificationSoundEnabled = false
        XCTAssertEqual(defaults.synchronizedSnapshots.last?["windows.notifications.soundEnabled"] as? Bool, false)
    }

    @MainActor
    func testImageUploadStaysWithItsChannelAndImageOnlyMessageCanSend() async throws {
        let service = FakeService(), images = FakeImageService(), url = try temporaryImage()
        await images.setSuspended(true)
        let store = await connected(service, imageService: images)
        store.addImages([url])
        XCTAssertFalse(store.canSend)
        await waitUntil { await images.pendingCount == 1 }
        await store.selectChannel("CHAN02")
        XCTAssertTrue(store.composerImages.isEmpty)
        await images.finishUpload()
        await store.selectChannel("CHAN01")
        await waitUntil { store.composerImages.first?.isUploading == false }
        XCTAssertTrue(store.canSend)
        XCTAssertEqual(store.composedDraft, "")
        await store.send()
        XCTAssertEqual(service.sentTexts, [""])
        XCTAssertEqual(service.sentImageSignedIDs, [[FakeImageService.result(for: url.lastPathComponent).signedID]])
        XCTAssertTrue(store.composerImages.isEmpty)
        XCTAssertFalse(store.canSend)
        let uploads = await images.uploads
        XCTAssertEqual(uploads.first?.mimeType, "image/png")
    }

    @MainActor
    func testOfficialImageFormatsReachUploadServiceWithoutLegacySignatureChecks() async throws {
        let images = FakeImageService(), store = await connected(FakeService(), imageService: images)
        let formats = [("avif", "image/avif"), ("heic", "image/heic"), ("heif", "image/heif"),
                       ("tiff", "image/tiff"), ("tif", "image/tiff"), ("unknown", "application/octet-stream")]
        let urls = try formats.map { try temporaryImage(fileExtension: $0.0) }
        store.addImages(urls)
        await waitUntil { store.composerImages.allSatisfy { !$0.isUploading } }
        XCTAssertTrue(store.canSend)
        XCTAssertTrue(store.composerImages.allSatisfy { $0.upload != nil && $0.error == nil })
        let uploads = await images.uploads
        for (url, format) in zip(urls, formats) {
            XCTAssertEqual(uploads.first { $0.fileName == url.lastPathComponent }?.mimeType, format.1)
        }
    }

    @MainActor
    func testFailedUploadBlocksSendAndCanBeRetried() async throws {
        let images = FakeImageService()
        await images.setUploadFailure(true)
        let store = await connected(FakeService(), imageService: images)
        store.draft = "photo"
        store.addImages([try temporaryImage()])
        await waitUntil { store.composerImages.first?.error != nil }
        XCTAssertFalse(store.canSend)
        await images.setUploadFailure(false)
        store.retryImage(store.composerImages[0].id)
        await waitUntil { store.composerImages.first?.upload != nil }
        XCTAssertTrue(store.canSend)
        XCTAssertNil(store.composerImages.first?.error)
        let count = await images.uploadCount
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testRemovingPendingUploadDiscardsItsLateResultWithoutCrossingChannels() async throws {
        let images = FakeImageService()
        await images.setSuspended(true)
        let store = await connected(FakeService(), imageService: images)
        store.addImages([try temporaryImage()])
        await waitUntil { await images.pendingCount == 1 }
        store.removeImage(store.composerImages[0].id)
        XCTAssertTrue(store.composerImages.isEmpty)
        await store.selectChannel("CHAN02")
        store.addImages([try temporaryImage()])
        await waitUntil { await images.pendingCount == 2 }
        let otherImageID = store.composerImages[0].id
        await images.finishUpload()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(store.composerImages.map(\.id), [otherImageID])
        XCTAssertNil(store.composerImages[0].upload)
        await images.finishUpload()
        await waitUntil { store.composerImages[0].upload != nil }
        await store.selectChannel("CHAN01")
        XCTAssertTrue(store.composerImages.isEmpty)
    }

    @MainActor
    func testLateUploadAfterAccountChangeDoesNotRestoreOldDraft() async throws {
        let service = FakeService(), images = FakeImageService()
        await images.setSuspended(true)
        let store = await connected(service, imageService: images)
        store.draft = "old account"
        store.addImages([try temporaryImage()])
        await waitUntil { await images.pendingCount == 1 }
        service.user = Profile(id: "USER02")
        let signedIn = await store.signIn(server: "http://localhost:9999", token: "other-token")
        XCTAssertTrue(signedIn)
        store.draft = "new account"
        store.addImages([try temporaryImage()])
        await waitUntil { await images.pendingCount == 2 }
        let newImageID = store.composerImages[0].id
        await images.finishUpload()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(store.draft, "new account")
        XCTAssertEqual(store.composerImages.map(\.id), [newImageID])
        XCTAssertNil(store.composerImages[0].upload)
        await images.finishUpload()
        await waitUntil { store.composerImages[0].upload != nil }
        XCTAssertEqual(store.profile?.id, "USER02")
        XCTAssertEqual(store.draft, "new account")
        XCTAssertEqual(store.composerImages.map(\.id), [newImageID])
    }

    @MainActor
    func testSignOutDuringSendDiscardsResponseAndAttachments() async throws {
        let service = FakeService(), images = FakeImageService(), store = await connected(service, imageService: images)
        store.addImages([try temporaryImage()])
        await waitUntil { store.composerImages.first?.upload != nil }
        service.suspendSend = true
        let sending = Task { await store.send() }
        await waitUntil { service.pendingSend != nil }
        store.signOut()
        service.pendingSend?.resume(returning: service.message(id: 2, text: ""))
        await sending.value
        XCTAssertTrue(store.composerImages.isEmpty)
        XCTAssertTrue(store.messages.isEmpty)
    }

    @MainActor
    func testRemovingReadyImageDiscardsItLocally() async throws {
        let images = FakeImageService(), store = await connected(FakeService(), imageService: images)
        store.addImages([try temporaryImage()])
        await waitUntil { store.composerImages.first?.upload != nil }
        store.removeImage(store.composerImages[0].id)
        XCTAssertTrue(store.composerImages.isEmpty)
        XCTAssertFalse(store.canSend)
    }

    @MainActor
    func testPreviewOrderDeterminesSignedIDOrderAfterOutOfOrderUploadCompletion() async throws {
        let service = FakeService(), images = FakeImageService()
        await images.setSuspended(true)
        let store = await connected(service, imageService: images)
        let firstURL = try temporaryImage(), secondURL = try temporaryImage()
        store.addImages([firstURL, secondURL])
        let firstID = store.composerImages[0].id, secondID = store.composerImages[1].id
        store.moveImage(firstID, to: 1)
        await waitUntil { await images.pendingCount == 2 }
        await images.finishUpload(at: 1)
        await images.finishUpload()
        await waitUntil { store.composerImages.allSatisfy { !$0.isUploading } }
        XCTAssertEqual(store.composerImages.map(\.id), [secondID, firstID])
        let expected = [secondURL, firstURL].map { FakeImageService.result(for: $0.lastPathComponent).signedID }
        XCTAssertEqual(store.imageSignedIDs, expected)
        await store.send()
        XCTAssertEqual(service.sentImageSignedIDs, [expected])
        XCTAssertEqual(service.sentTexts, [""])
    }

    @MainActor
    func testImagesDoNotConsumeTextLimitAndFailedSendPreservesSignedIDs() async throws {
        let service = FakeService(), images = FakeImageService(), store = await connected(service, imageService: images)
        store.addImages([try temporaryImage()])
        await waitUntil { store.composerImages.first?.upload != nil }
        let signedIDs = store.imageSignedIDs
        store.draft = String(repeating: "a", count: 4000)
        XCTAssertTrue(store.canSend)
        store.draft.append("a")
        XCTAssertFalse(store.canSend)
        store.draft = "with photo"; service.failSend = true
        await store.send()
        XCTAssertEqual(store.imageSignedIDs, signedIDs)
        XCTAssertEqual(store.draft, "with photo")
        service.failSend = false
        await store.send()
        XCTAssertEqual(service.sendKeys[0], service.sendKeys[1])
        XCTAssertEqual(service.sentTexts, ["with photo", "with photo"])
        XCTAssertEqual(service.sentImageSignedIDs, [signedIDs, signedIDs])
        XCTAssertTrue(store.composerImages.isEmpty)
    }

    @MainActor
    func testReorderingAfterFailedSendUsesNewIdempotencyKey() async throws {
        let service = FakeService(), images = FakeImageService(), store = await connected(service, imageService: images)
        store.addImages([try temporaryImage(), try temporaryImage()])
        await waitUntil { store.composerImages.allSatisfy { !$0.isUploading } }
        service.failSend = true
        await store.send()
        let original = store.imageSignedIDs
        store.moveImage(store.composerImages[0].id, to: 1)
        service.failSend = false
        await store.send()
        XCTAssertNotEqual(service.sendKeys[0], service.sendKeys[1])
        XCTAssertEqual(service.sentImageSignedIDs, [original, Array(original.reversed())])
    }

    @MainActor
    func testSearchIsScopedSortedAndDoesNotMarkTimelineRead() async {
        let service = FakeService(), store = await connected(service)
        service.searchResults = [service.message(id: 8), service.message(id: 3), service.message(id: 20, channel: "CHAN02")]
        store.openSearch()
        await store.markRead()
        XCTAssertTrue(service.readIDs.isEmpty, "Opening search must suspend automatic read receipts before submitting")
        store.searchQuery = " hello "
        await store.searchSelectedChannel()
        XCTAssertEqual(store.displayedMessages.map(\.id), [3, 8])
        XCTAssertEqual(store.messages.map(\.id), [1])
        XCTAssertEqual(service.searchCalls.first?.0, "CHAN01")
        XCTAssertEqual(service.searchCalls.first?.1, "hello")
        await store.markRead()
        XCTAssertTrue(service.readIDs.isEmpty)
        store.searchQuery = "edited query"
        XCTAssertNil(store.searchResults)
        await store.markRead()
        XCTAssertTrue(service.readIDs.isEmpty, "Editing search must not mark the restored timeline as read")
        store.closeSearch()
        XCTAssertEqual(store.displayedMessages.map(\.id), [1])
        await store.markRead()
        XCTAssertEqual(service.readIDs, [1])
    }

    @MainActor
    func testStaleSearchCannotReplaceNewQueryOrReopenAfterClose() async {
        let service = FakeService(), store = await connected(service)
        service.suspendSearch = true
        store.openSearch(); store.searchQuery = "first"
        let first = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 1 }
        store.searchQuery = "second"
        let second = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 2 }
        service.pendingSearches[1].resume(returning: [service.message(id: 9, text: "second")])
        await second.value
        service.pendingSearches[0].resume(returning: [service.message(id: 8, text: "first")])
        await first.value
        XCTAssertEqual(store.searchResults?.map(\.id), [9])
        store.searchQuery = "third"
        let third = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 3 }
        store.closeSearch()
        service.pendingSearches[2].resume(returning: [service.message(id: 10)])
        await third.value
        XCTAssertNil(store.searchResults)
        XCTAssertFalse(store.isSearching)
        XCTAssertFalse(store.isSearchOpen)
    }

    @MainActor
    func testSearchResponseIsDiscardedAfterChannelChangeOrSignOut() async {
        let service = FakeService(), store = await connected(service)
        service.suspendSearch = true
        store.openSearch(); store.searchQuery = "first"
        let search = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 1 }
        await store.selectChannel("CHAN02")
        service.pendingSearches[0].resume(returning: [service.message(id: 10)])
        await search.value
        XCTAssertFalse(store.isSearchOpen)
        XCTAssertNil(store.searchResults)
        XCTAssertTrue(store.displayedMessages.allSatisfy { $0.channel.id == "CHAN02" })
        store.openSearch(); store.searchQuery = "second"
        let searchAfter = Task { await store.searchSelectedChannel() }
        await waitUntil { service.pendingSearches.count == 2 }
        store.signOut()
        service.pendingSearches[1].resume(returning: [service.message(id: 11, channel: "CHAN02")])
        await searchAfter.value
        XCTAssertNil(store.searchResults)
        XCTAssertTrue(store.messages.isEmpty)
    }

    @MainActor
    func testSearchErrorsAndTooShortQueryAreVisibleAndRetryable() async {
        let service = FakeService(), store = await connected(service)
        store.openSearch(); store.searchQuery = "x"
        await store.searchSelectedChannel()
        XCTAssertTrue(service.searchCalls.isEmpty)
        XCTAssertNotNil(store.searchError)
        store.searchQuery = "test"; service.failSearch = true
        await store.searchSelectedChannel()
        XCTAssertNotNil(store.searchError)
        XCTAssertFalse(store.isSearching)
        service.failSearch = false
        await store.searchSelectedChannel()
        XCTAssertNil(store.searchError)
        XCTAssertEqual(store.searchResults, [])
    }

    @MainActor
    func testNotificationsRespectActiveReadingOwnMessagesDuplicatesAndTogglePersistence() async throws {
        let service = FakeService(), defaults = isolatedDefaults(), store = await connected(service, defaults: defaults)
        XCTAssertEqual(store.notificationTarget, .mentionsAndDirectMessages)
        XCTAssertTrue(store.notificationSoundEnabled)
        store.notificationTarget = .allMessages
        store.notificationSoundEnabled = false
        var notified: [Int] = []
        store.onNotify = { message, _ in notified.append(message.id) }
        func incoming(_ id: Int, channel: String = "CHAN01") -> Message {
            var message = service.message(id: id, channel: channel)
            message.profile = Profile(id: "OTHER", displayName: "Other")
            return message
        }
        store.receive(try event(incoming(2))) // Already reading.
        store.isActive = false
        store.receive(try event(incoming(3)))
        store.receive(try event(incoming(3)))
        store.receive(try event(incoming(4), name: "message_updated"))
        store.receive(try event(service.message(id: 5)))
        XCTAssertEqual(notified, [3])
        store.isActive = true; store.isAtBottom = false
        store.receive(try event(incoming(6)))
        store.isAtBottom = true
        store.receive(try event(incoming(7, channel: "CHAN02")))
        XCTAssertEqual(notified, [3, 6, 7])
        store.openSearch()
        store.receive(try event(incoming(8)))
        store.searchQuery = "editing query"
        store.receive(try event(incoming(9)))
        XCTAssertEqual(notified, [3, 6, 7, 8, 9], "An active search is not reading the selected timeline")
        store.closeSearch()
        store.receive(try event(incoming(10)))
        XCTAssertEqual(notified, [3, 6, 7, 8, 9])
        store.notificationsEnabled = false
        store.receive(try event(incoming(11, channel: "CHAN02")))
        XCTAssertEqual(notified, [3, 6, 7, 8, 9])
        let restored = await connected(service, defaults: defaults)
        XCTAssertFalse(restored.notificationsEnabled)
        XCTAssertEqual(restored.notificationTarget, .allMessages)
        XCTAssertFalse(restored.notificationSoundEnabled)
    }

    @MainActor
    func testNotificationMembershipPoliciesAndReadCursor() async throws {
        let service = FakeService()
        service.channels[0].membership?.notificationPolicy = "only_mentions"
        service.channels[0].membership?.latestReadMessageID = 4
        let store = await connected(service)
        store.isActive = false
        var notified: [Int] = []
        store.onNotify = { message, _ in notified.append(message.id) }
        func incoming(_ id: Int, mention: Bool = true) -> Message {
            var message = service.message(id: id, text: mention ? "<@USER01|tester> hello" : "ordinary")
            message.profile = Profile(id: "OTHER")
            return message
        }
        store.receive(try event(incoming(3)))
        store.receive(try event(incoming(5, mention: false)))
        store.receive(try event(incoming(6)))
        XCTAssertEqual(notified, [6])
        service.channels[0].membership?.disableNotification = true
        await store.refresh()
        store.receive(try event(incoming(7)))
        service.channels[0].membership?.disableNotification = false
        service.channels[0].membership?.muted = true
        await store.refresh()
        store.receive(try event(incoming(8)))
        service.channels[0].membership?.muted = false
        service.channels[0].membership?.notificationPolicy = "none"
        await store.refresh()
        store.receive(try event(incoming(9)))
        XCTAssertEqual(notified, [6])
    }
}
