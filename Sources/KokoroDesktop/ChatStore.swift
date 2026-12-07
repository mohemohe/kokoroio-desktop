import AppKit
import Combine
import KokoroCore
import UniformTypeIdentifiers

struct ComposerImage: Identifiable {
    let id: UUID
    let fileName: String
    let thumbnail: NSImage?
    var upload: ImageUpload?
    var isUploading = true
    var error: String?
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var channels: [Channel] = [] {
        didSet {
            let dockTile = NSApplication.shared.dockTile
            dockTile.badgeLabel = totalUnreadBadgeLabel
            dockTile.display()
        }
    }
    @Published var selectedChannelID: String?
    @Published private(set) var pinnedChannelIDs: Set<String> = []
    @Published var messages: [Message] = []
    @Published var isLoadingMessages = false
    @Published var isLoadingMore = false
    @Published var hasMoreMessages = false
    @Published var isSending = false
    @Published var errorMessage: String?
    @Published var draft = ""
    @Published private(set) var composerImages: [ComposerImage] = []
    @Published var channelSearch = ""
    @Published var isSearchOpen = false
    @Published var searchQuery = ""
    @Published private(set) var searchResults: [Message]?
    @Published private(set) var isSearching = false
    @Published private(set) var searchError: String?
    @Published var profile: Profile?
    @Published var connectionLabel = "未接続"
    @Published var isConnected = false
    @Published var unreadOnly = false
    @Published var isAtBottom = true
    @Published var isSignedIn = false
    @Published var isSigningIn = false
    @Published var serverURL = "https://kokoro.io"
    @Published var signInError: String?

    let notifications: NotificationService
    private let defaults: UserDefaults
    private var client: APIClient?
    private let realtime = RealtimeClient()
    private var credential: Credential?
    private var sessionID = UUID()
    private var signInAttemptID = UUID()
    private var selectionID = UUID()
    private var drafts: [String: String] = [:]
    private var imagesByChannel: [String: [ComposerImage]] = [:]
    private var imageTasks: [UUID: Task<Void, Never>] = [:]
    private var cache: [String: [Message]] = [:]
    private var confirmedTails: [String: Int] = [:]
    private var pendingSends: [String: (text: String, imageSignedIDs: [String], key: String)] = [:]
    private var seenEvents: Set<Int> = []
    private var eventRevision = 0
    private var messageRevisions: [Int: Int] = [:]
    private var loadedRevisions: [Int: Int] = [:]
    private var deferredUpdates: [Int: (message: Message, revision: Int)] = [:]
    private var deferredUpdateOrder: [Int] = []
    private static let maximumDeferredUpdates = 200
    private var readTasks: [String: Task<Void, Never>] = [:]
    private var isConversationActive = false
    private var activityObserver: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var searchRequestID = UUID()
    private var embedFallback = MessageEmbedFallback()
    private var embedFallbackTask: Task<Void, Never>?
    private var embedFallbackRequestID: UUID?
    private var reactionInFlight: Set<String> = []

    init(notifications: NotificationService, defaults: UserDefaults = .standard) {
        self.notifications = notifications
        self.defaults = defaults
        notifications.onOpenChannel = { [weak self] id in
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            self?.selectChannel(id)
        }
        realtime.onEvent = { [weak self] event in self?.receive(event) }
        realtime.onHTML = { [weak self] html in self?.receiveEmbedHTML(html) }
        realtime.onStateChange = { [weak self] state in self?.setConnectionState(state) }
        activityObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.markSelectedChannelRead()
                self?.refresh()
            }
        }
    }

    var selectedChannel: Channel? { channels.first { $0.id == selectedChannelID } }
    var canAddImages: Bool { client != nil && selectedChannelID != nil && !isSending }
    var composedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var imageSignedIDs: [String] { composerImages.compactMap { $0.upload?.signedID } }
    var canSendDraft: Bool {
        !isSending && client != nil && selectedChannelID != nil
            && (!composedDraft.isEmpty || !imageSignedIDs.isEmpty)
            && composedDraft.unicodeScalars.count <= 4_000
            && composerImages.allSatisfy { !$0.isUploading && $0.error == nil && $0.upload != nil }
    }

    func addImages(_ urls: [URL]) {
        guard canAddImages else { return }
        for url in urls {
            let previewAccess = url.startAccessingSecurityScopedResource()
            let thumbnail = NSImage(contentsOf: url)
            if previewAccess { url.stopAccessingSecurityScopedResource() }
            addImage(fileName: url.lastPathComponent, thumbnail: thumbnail) {
                try await Task.detached(priority: .utility) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url)
                    let mimeType = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.preferredMIMEType
                        ?? "application/octet-stream"
                    return (data, mimeType)
                }.value
            }
        }
    }

    func addImageData(_ data: Data, fileName: String, mimeType: String) {
        guard canAddImages else { return }
        addImage(fileName: fileName, thumbnail: NSImage(data: data)) { (data, mimeType) }
    }

    private func addImage(
        fileName: String,
        thumbnail: NSImage?,
        loadData: @escaping @Sendable () async throws -> (Data, String)
    ) {
        guard canAddImages, let channelID = selectedChannelID, let api = client else { return }
        let id = UUID()
        let session = sessionID
        setImages(images(in: channelID) + [ComposerImage(id: id, fileName: fileName, thumbnail: thumbnail)], in: channelID)
        imageTasks[id] = Task { [weak self] in
            defer {
                if let self, self.sessionID == session { self.imageTasks[id] = nil }
            }
            do {
                let (data, mimeType) = try await loadData()
                try Task.checkCancellation()
                guard let self, self.sessionID == session, self.image(id, in: channelID) != nil else { return }
                let upload = try await api.uploadImage(data: data, fileName: fileName, mimeType: mimeType)
                try Task.checkCancellation()
                guard self.sessionID == session, self.image(id, in: channelID) != nil else { return }
                self.updateImage(id, in: channelID) { image in
                    image.upload = upload
                    image.isUploading = false
                }
            } catch {
                guard !Task.isCancelled, let self, self.sessionID == session else { return }
                self.updateImage(id, in: channelID) { image in
                    image.isUploading = false
                    image.error = error.localizedDescription
                }
            }
        }
    }

    func removeImage(_ id: UUID) {
        guard let channelID = selectedChannelID, !isSending, image(id, in: channelID) != nil else { return }
        imageTasks.removeValue(forKey: id)?.cancel()
        // The server purges unattached uploads; removing a draft needs no delete request.
        removeLocalImage(id, from: channelID)
    }

    func moveImage(_ id: UUID, to targetID: UUID) {
        guard let channelID = selectedChannelID, !isSending, id != targetID else { return }
        var images = images(in: channelID)
        guard let source = images.firstIndex(where: { $0.id == id }),
              let target = images.firstIndex(where: { $0.id == targetID }) else { return }
        let image = images.remove(at: source)
        images.insert(image, at: target)
        setImages(images, in: channelID)
    }

    private func image(_ id: UUID, in channelID: String) -> ComposerImage? {
        images(in: channelID).first { $0.id == id }
    }

    private func images(in channelID: String) -> [ComposerImage] {
        channelID == selectedChannelID ? composerImages : imagesByChannel[channelID] ?? []
    }

    private func setImages(_ images: [ComposerImage], in channelID: String) {
        imagesByChannel[channelID] = images
        if selectedChannelID == channelID { composerImages = images }
    }

    private func updateImage(_ id: UUID, in channelID: String, _ change: (inout ComposerImage) -> Void) {
        var images = images(in: channelID)
        guard let index = images.firstIndex(where: { $0.id == id }) else { return }
        change(&images[index])
        setImages(images, in: channelID)
    }

    private func removeLocalImage(_ id: UUID, from channelID: String) {
        setImages(images(in: channelID).filter { $0.id != id }, in: channelID)
    }
    var isShowingSearchResults: Bool { searchResults != nil }
    var displayedMessages: [Message] { searchResults ?? messages }
    var filteredChannels: [Channel] {
        channels.filter { channel in
            (!unreadOnly || channel.unreadCount > 0) &&
            (channelSearch.isEmpty || channel.name.localizedCaseInsensitiveContains(channelSearch))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    var filteredPinnedChannels: [Channel] {
        filteredChannels.filter { pinnedChannelIDs.contains($0.id) }
    }

    func isChannelPinned(_ id: String) -> Bool {
        pinnedChannelIDs.contains(id)
    }

    func toggleChannelPin(_ id: String) {
        guard channels.contains(where: { $0.id == id }), let credential, let profile else { return }
        if !pinnedChannelIDs.insert(id).inserted {
            pinnedChannelIDs.remove(id)
        }
        defaults.set(pinnedChannelIDs.sorted(), forKey: pinnedChannelsKey(server: credential.baseURL, profileID: profile.id))
    }

    var totalUnreadCount: Int { channels.reduce(0) { $0 + $1.unreadCount } }
    var totalUnreadBadgeLabel: String? {
        let count = totalUnreadCount
        return count > 0 ? (count > 99 ? "99+" : String(count)) : nil
    }

    func restoreSession() async {
        do {
            if let saved = try CredentialStore.load() {
                serverURL = saved.baseURL.absoluteString
                await signIn(server: serverURL, token: saved.token, persist: false)
            }
        } catch { signInError = error.localizedDescription }
    }

    func signIn(server: String, token: String, persist: Bool = true) async {
        guard !isSigningIn else { return }
        guard let url = Self.validatedServerURL(server), !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            signInError = "HTTPSのサーバーURLとアクセストークンを入力してください。ローカル開発ではHTTPも使えます。"
            return
        }
        isSigningIn = true
        let attempt = UUID()
        signInAttemptID = attempt
        signInError = nil
        defer { if signInAttemptID == attempt { isSigningIn = false } }
        let candidate = Credential(baseURL: url, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        let api = APIClient(baseURL: url, token: candidate.token)
        do {
            async let fetchedProfile = api.fetchProfile()
            async let fetchedChannels = api.fetchChannels()
            let (user, memberships) = try await (fetchedProfile, fetchedChannels)
            let counted = try await accurateUnreadCounts(memberships, api: api, profileID: user.id)
            guard signInAttemptID == attempt else { return }
            if persist { try CredentialStore.save(candidate) }
            resetSession()
            credential = candidate
            client = api
            profile = user
            serverURL = url.absoluteString
            pinnedChannelIDs = Set(defaults.stringArray(forKey: pinnedChannelsKey(server: url, profileID: user.id)) ?? [])
            channels = normalize(counted)
            isSignedIn = true
            realtime.connect(baseURL: url, accessToken: candidate.token, channelIDs: channels.map(\.id))
            let savedChannelID = defaults.string(forKey: selectionKey(server: url, profileID: user.id))
            if let savedChannelID, channels.contains(where: { $0.id == savedChannelID }) {
                selectChannel(savedChannelID)
            } else if let first = channels.first {
                selectChannel(first.id)
            }
            await notifications.refreshAuthorizationStatus()
        } catch { if signInAttemptID == attempt { signInError = error.localizedDescription } }
    }

    static func validatedServerURL(_ input: String) -> URL? {
        try? APIClient.validatedServerURL(input)
    }

    func selectChannel(_ id: String) {
        guard channels.contains(where: { $0.id == id }) else { return }
        closeSearch()
        if let previous = selectedChannelID {
            drafts[previous] = draft
            imagesByChannel[previous] = composerImages
        }
        selectedChannelID = id
        if let credential, let profile {
            defaults.set(id, forKey: selectionKey(server: credential.baseURL, profileID: profile.id))
        }
        draft = drafts[id] ?? ""
        composerImages = imagesByChannel[id] ?? []
        selectionID = UUID()
        showCachedMessages(in: id)
        isAtBottom = true
        isLoadingMore = false
        let selection = selectionID
        let session = sessionID
        isLoadingMessages = true
        Task { [weak self] in
            guard let self, let api = self.client else { return }
            do {
                let firstPageCount = try await self.synchronizeChannel(id, api: api, session: session)
                guard self.sessionID == session else { return }
                guard self.selectionID == selection else { return }
                self.showCachedMessages(in: id)
                self.hasMoreMessages = firstPageCount == 50
                self.isLoadingMessages = false
                await self.markSelectedChannelRead()
            } catch {
                guard self.sessionID == session, self.selectionID == selection else { return }
                self.isLoadingMessages = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func selectionKey(server: URL, profileID: String) -> String {
        "selectedChannel.\(server.absoluteString).\(profileID)"
    }

    private func pinnedChannelsKey(server: URL, profileID: String) -> String {
        "pinnedChannels.\(server.absoluteString).\(profileID)"
    }

    func openSearch() {
        isSearchOpen = true
    }

    func closeSearch() {
        searchTask?.cancel()
        searchTask = nil
        searchRequestID = UUID()
        isSearchOpen = false
        searchQuery = ""
        searchResults = nil
        isSearching = false
        searchError = nil
    }

    func searchSelectedChannel() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2, let channelID = selectedChannelID, let api = client else { return }
        searchTask?.cancel()
        let requestID = UUID()
        searchRequestID = requestID
        let session = sessionID
        let startedRevision = eventRevision
        searchResults = []
        searchError = nil
        isSearching = true
        searchTask = Task { [weak self] in
            do {
                let found = try await api.searchMessages(channelID: channelID, query: query)
                guard let self, self.sessionID == session, self.searchRequestID == requestID,
                      self.selectedChannelID == channelID, self.isSearchOpen else { return }
                var published: [Message] = []
                for result in found.sorted(by: { $0.id < $1.id }) {
                    let reconciled = self.reconcileResponseMessage(result, channelID: channelID, startedAt: startedRevision)
                    if case .deferred = reconciled.source, reconciled.message.isDeleted { continue }
                    if case .cache = reconciled.source, reconciled.message.isDeleted { continue }
                    published.append(reconciled.message)
                }
                self.searchResults = published
                self.isSearching = false
                self.searchTask = nil
            } catch {
                guard let self, self.sessionID == session, self.searchRequestID == requestID,
                      self.selectedChannelID == channelID, self.isSearchOpen, !Task.isCancelled else { return }
                self.isSearching = false
                self.searchError = error.localizedDescription
                self.searchTask = nil
            }
        }
    }

    func loadOlderMessages() {
        guard !isLoadingMore, !isLoadingMessages, hasMoreMessages, let api = client,
              let id = selectedChannelID, let first = messages.first else { return }
        isLoadingMore = true
        let selection = selectionID
        let session = sessionID
        let revision = eventRevision
        Task {
            do {
                let page = try await api.fetchMessages(channelID: id, before: first.id)
                guard self.sessionID == session else { return }
                self.mergeREST(page, channelID: id, startedAt: revision)
                guard self.selectionID == selection else { return }
                self.showCachedMessages(in: id)
                self.hasMoreMessages = page.count == 50
                self.isLoadingMore = false
            } catch {
                guard self.sessionID == session, self.selectionID == selection else { return }
                self.isLoadingMore = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func sendMessage() {
        guard canSendDraft, let channel = selectedChannel else { return }
        let text = composedDraft
        guard let api = client else { return }
        let signedIDs = imageSignedIDs
        let pending = pendingSends[channel.id]
        let key = pending?.text == text && pending?.imageSignedIDs == signedIDs
            ? pending!.key : UUID().uuidString.lowercased()
        pendingSends[channel.id] = (text, signedIDs, key)
        isSending = true
        let session = sessionID
        let originalDraft = draft
        let revision = eventRevision
        Task {
            do {
                let message = try await api.sendMessage(channelID: channel.id, text: text, imageSignedIDs: signedIDs, idempotentKey: key)
                guard self.sessionID == session else { return }
                self.mergeREST([message], channelID: channel.id, startedAt: revision)
                self.pendingSends[channel.id] = nil
                if self.selectedChannelID == channel.id {
                    self.showCachedMessages(in: channel.id)
                    if self.draft == originalDraft { self.draft = ""; self.drafts[channel.id] = "" }
                    self.isAtBottom = true
                } else if self.drafts[channel.id] == originalDraft { self.drafts[channel.id] = "" }
                self.setImages([], in: channel.id)
                self.isSending = false
                await self.markSelectedChannelRead()
            } catch {
                guard self.sessionID == session else { return }
                self.isSending = false
                self.errorMessage = error.localizedDescription + " 入力内容は保持されています。同じ内容を再送すると重複投稿を防ぎます。"
            }
        }
    }

    func toggleReaction(_ emoji: String, on message: Message) {
        updateReaction(emoji, on: message, alwaysAdd: false)
    }

    func addReaction(_ emoji: String, to message: Message) {
        updateReaction(emoji, on: message, alwaysAdd: true)
    }

    private func updateReaction(_ emoji: String, on message: Message, alwaysAdd: Bool) {
        let currentMessage = freshestStoredMessage(id: message.id, channelID: message.channel.id) ?? message
        guard ReactionRules.canReact(to: message), ReactionRules.canReact(to: currentMessage), let api = client, let profile else { return }
        let key = "\(currentMessage.id)|\(emoji)"
        guard !reactionInFlight.contains(key) else { return }
        let action: ReactionRules.Action = alwaysAdd ? .add : ReactionRules.toggleAction(for: emoji, in: currentMessage, profileID: profile.id)
        if action == .add, ReactionRules.exceedsKindLimit(adding: emoji, to: currentMessage) {
            errorMessage = "リアクションは1つのメッセージにつき20種類までです"
            return
        }
        let requestRevision = messageRevisions[currentMessage.id] ?? 0
        reactionInFlight.insert(key)
        let session = sessionID
        Task {
            defer {
                if self.sessionID == session { self.reactionInFlight.remove(key) }
            }
            do {
                let updated: Message
                if action == .remove {
                    updated = try await api.removeReaction(messageID: currentMessage.id, emoji: emoji)
                } else {
                    updated = try await api.addReaction(messageID: currentMessage.id, emoji: emoji)
                }
                guard self.sessionID == session else { return }
                if (self.messageRevisions[currentMessage.id] ?? 0) == requestRevision {
                    self.applyReactionResponse(updated)
                } else {
                    await self.reconcileReactionResponse(messageID: currentMessage.id, channelID: currentMessage.channel.id, api: api, session: session)
                }
            } catch {
                guard self.sessionID == session else { return }
                self.errorMessage = "リアクションを更新できませんでした: \(error.localizedDescription)"
            }
        }
    }

    private func applyReactionResponse(_ message: Message) {
        let channelID = message.channel.id
        guard channels.contains(where: { $0.id == channelID }) else { refresh(); return }
        let cachedCopy = cache[channelID]?.first(where: { $0.id == message.id })
        let searchCopy = searchResults?.first(where: { $0.id == message.id })
        let deferred = deferredUpdates[message.id]
        let cacheIsDeleted = cachedCopy?.isDeleted == true
        let searchIsDeleted = searchCopy?.isDeleted == true
        let deferredIsDeleted = deferred.map { $0.message.isDeleted } == true
        let hasDeletedCopy = cacheIsDeleted || searchIsDeleted || deferredIsDeleted
        let canPatchCache = cachedCopy != nil && !cacheIsDeleted
        let canPatchSearch = searchCopy != nil && !searchIsDeleted
        let canPatchDeferred = deferred != nil && !deferredIsDeleted
        let shouldRecordDeferred = deferred == nil && cachedCopy == nil && !hasDeletedCopy
        guard canPatchCache || canPatchSearch || canPatchDeferred || shouldRecordDeferred else { return }

        var preservesRenderedContent = false
        if let cachedCopy, canPatchCache {
            preservesRenderedContent = sameRenderedContent(cachedCopy, message)
        } else if let searchCopy, canPatchSearch {
            preservesRenderedContent = sameRenderedContent(searchCopy, message)
        } else if let deferred, canPatchDeferred {
            preservesRenderedContent = sameRenderedContent(deferred.message, message)
        }

        eventRevision += 1
        messageRevisions[message.id] = eventRevision
        if canPatchCache, var cached = cache[channelID],
           let index = cached.firstIndex(where: { $0.id == message.id }) {
            cached[index] = message
            cache[channelID] = cached
        }
        if canPatchSearch { updateSearchResults(with: message) }
        if canPatchDeferred {
            deferredUpdates[message.id] = (message: message, revision: eventRevision)
        } else if shouldRecordDeferred {
            recordDeferredUpdate(message, revision: eventRevision)
        }
        if !preservesRenderedContent { embedFallback.invalidate(messageID: message.id) }
        if selectedChannelID == channelID { showCachedMessages(in: channelID) }
    }

    private func freshestStoredMessage(id: Int, channelID: String) -> Message? {
        if let result = searchResults?.first(where: { $0.id == id }) { return result }
        return cache[channelID]?.first(where: { $0.id == id })
    }

    private func reconcileReactionResponse(messageID: Int, channelID: String, api: APIClient, session: UUID) async {
        guard sessionID == session, hasReactionRecoveryCopy(messageID: messageID, channelID: channelID) else { return }
        do {
            let revisionBeforeFetch = messageRevisions[messageID] ?? 0
            let reactions = try await api.reactions(messageID: messageID)
            guard sessionID == session,
                  (messageRevisions[messageID] ?? 0) == revisionBeforeFetch else { return }
            applyRecoveredReactions(reactions, messageID: messageID, channelID: channelID)
        } catch {
            return
        }
    }

    private func hasReactionRecoveryCopy(messageID: Int, channelID: String) -> Bool {
        if let cached = cache[channelID]?.first(where: { $0.id == messageID }), !cached.isDeleted { return true }
        if let result = searchResults?.first(where: { $0.id == messageID }), !result.isDeleted { return true }
        if let deferred = deferredUpdates[messageID], !deferred.message.isDeleted { return true }
        return false
    }

    private func applyRecoveredReactions(_ reactions: [MessageReaction], messageID: Int, channelID: String) {
        var patchedTimeline = false
        var patchedSearch = false
        var patchedDeferred: Message?
        if var cached = cache[channelID],
           let index = cached.firstIndex(where: { $0.id == messageID }),
           !cached[index].isDeleted {
            cached[index].reactions = reactions
            cache[channelID] = cached
            patchedTimeline = true
        }
        if var results = searchResults,
           let index = results.firstIndex(where: { $0.id == messageID }),
           !results[index].isDeleted {
            results[index].reactions = reactions
            searchResults = results
            patchedSearch = true
        }
        if let deferred = deferredUpdates[messageID], !deferred.message.isDeleted {
            var message = deferred.message
            message.reactions = reactions
            patchedDeferred = message
        }
        guard patchedTimeline || patchedSearch || patchedDeferred != nil else { return }
        eventRevision += 1
        messageRevisions[messageID] = eventRevision
        if let patchedDeferred {
            deferredUpdates[messageID] = (message: patchedDeferred, revision: eventRevision)
        }
        if patchedTimeline, selectedChannelID == channelID { showCachedMessages(in: channelID) }
    }

    private var isReadingSelectedChannel: Bool {
        NSApp.isActive && isConversationActive && isAtBottom && !isShowingSearchResults && !isLoadingMessages
    }

    func setConversationActive(_ active: Bool) {
        isConversationActive = active
        if active, let id = selectedChannelID {
            Task { await markSelectedChannelRead(expectedChannelID: id) }
        }
    }

    func markSelectedChannelRead(expectedChannelID: String? = nil) async {
        guard isReadingSelectedChannel, let api = client, let channel = selectedChannel,
              expectedChannelID == nil || expectedChannelID == channel.id,
              let membership = channel.membership, let tail = messages.last, tail.channel.id == channel.id,
              tail.id >= (channel.latestMessageID ?? 0) else { return }
        let latest = tail.id
        guard latest > membership.latestReadMessageID, readTasks[channel.id] == nil else { return }
        let session = sessionID
        let selection = selectionID
        let task = Task { [weak self] in
            guard let self, self.sessionID == session else { return }
            guard self.selectionID == selection, self.isReadingSelectedChannel else {
                self.readTasks[channel.id] = nil
                return
            }
            var succeeded = false
            do {
                _ = try await api.markRead(membershipID: membership.id, messageID: latest)
                guard self.sessionID == session else { return }
                if let index = self.channels.firstIndex(where: { $0.id == channel.id }) {
                    let acknowledged = max(self.channels[index].membership?.latestReadMessageID ?? 0, latest)
                    self.channels[index].membership?.latestReadMessageID = acknowledged
                    self.channels[index].membership?.unreadCount = (self.cache[channel.id] ?? []).filter { $0.id > acknowledged && $0.profile.id != self.profile?.id }.count
                }
                succeeded = true
            } catch {
                // Reading never discards the timeline. A later activation retries this boundary.
            }
            guard self.sessionID == session else { return }
            self.readTasks[channel.id] = nil
            if succeeded, self.selectedChannelID == channel.id, (self.messages.last?.id ?? 0) > latest {
                await self.markSelectedChannelRead()
            }
        }
        readTasks[channel.id] = task
        await task.value
    }

    func refresh() {
        guard isSignedIn, refreshTask == nil, let api = client else { return }
        if case .failed = realtime.state { realtime.reconnect() }
        let session = sessionID
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.sessionID == session { self.refreshTask = nil } }
            do {
                let memberships = try await api.fetchChannels()
                let updated = try await self.accurateUnreadCounts(memberships, api: api, profileID: self.profile?.id ?? "")
                guard self.sessionID == session else { return }
                self.channels = self.normalize(updated)
                if let pendingChannel = self.embedFallback.pendingChannelID,
                   !self.channels.contains(where: { $0.id == pendingChannel }) {
                    self.resetEmbedFallback()
                }
                self.realtime.updateSubscriptions(channelIDs: self.channels.map(\.id))
                if let id = self.selectedChannelID, self.channels.contains(where: { $0.id == id }) {
                    _ = try await self.synchronizeChannel(id, api: api, session: session)
                    guard self.sessionID == session else { return }
                    if self.selectedChannelID == id {
                        self.showCachedMessages(in: id)
                        await self.markSelectedChannelRead()
                    }
                } else if let first = self.channels.first { self.selectChannel(first.id) }
                else { self.selectedChannelID = nil; self.messages = [] }
            } catch {
                guard self.sessionID == session, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Only REST-confirmed tails are boundaries: a newer socket event must not hide a gap.
    private func synchronizeChannel(_ id: String, api: APIClient, session: UUID) async throws -> Int {
        let boundary = confirmedTails[id]
        let revision = eventRevision
        var before: Int?
        var gathered: [Message] = []
        var firstPageCount = 0
        repeat {
            try Task.checkCancellation()
            let page = try await api.fetchMessages(channelID: id, before: before)
            guard sessionID == session else { throw CancellationError() }
            if before == nil { firstPageCount = page.count }
            gathered += page
            guard let minimum = page.map(\.id).min(), page.count == 50,
                  let boundary, minimum > boundary else { break }
            before = minimum
        } while true
        mergeREST(gathered, channelID: id, startedAt: revision)
        if let tail = gathered.map(\.id).max() { confirmedTails[id] = max(confirmedTails[id] ?? 0, tail) }
        return firstPageCount
    }

    private enum ResponseMessageSource {
        case rest
        case cache
        case deferred
    }

    private func sameRenderedContent(_ a: Message, _ b: Message) -> Bool {
        var x = b
        x.reactions = a.reactions
        x.channel = a.channel
        return x == a
    }

    private func reconcileResponseMessage(
        _ row: Message,
        channelID: String,
        startedAt revision: Int
    ) -> (message: Message, source: ResponseMessageSource) {
        if (messageRevisions[row.id] ?? 0) > revision,
           let cached = cache[channelID]?.first(where: { $0.id == row.id }) {
            return (cached, .cache)
        }
        if let deferred = deferredUpdates[row.id], shouldPreferDeferred(deferred, for: row.id) {
            return (deferred.message, .deferred)
        }
        return (row, .rest)
    }

    private func shouldPreferDeferred(_ deferred: (message: Message, revision: Int), for messageID: Int) -> Bool {
        guard let loadedRevision = loadedRevisions[messageID] else { return true }
        return deferred.revision > loadedRevision
    }

    private func recordDeferredUpdate(_ message: Message, revision: Int) {
        if deferredUpdates[message.id] == nil {
            deferredUpdateOrder.append(message.id)
        }
        deferredUpdates[message.id] = (message: message, revision: revision)
        while deferredUpdateOrder.count > Self.maximumDeferredUpdates {
            let oldest = deferredUpdateOrder.removeFirst()
            deferredUpdates[oldest] = nil
        }
    }

    private func removeDeferredUpdate(for messageID: Int) {
        guard deferredUpdates.removeValue(forKey: messageID) != nil else { return }
        deferredUpdateOrder.removeAll { $0 == messageID }
    }

    private func mergeREST(_ incoming: [Message], channelID: String, startedAt revision: Int) {
        let existing = cache[channelID] ?? []
        var eligible: [Message] = []
        var replacedMessageIDs: Set<Int> = []
        for row in incoming {
            let reconciled = reconcileResponseMessage(row, channelID: channelID, startedAt: revision)
            if case .rest = reconciled.source,
               let current = existing.first(where: { $0.id == row.id }),
               !sameRenderedContent(current, reconciled.message) {
                replacedMessageIDs.insert(row.id)
            }
            if case .deferred = reconciled.source, reconciled.message.isDeleted { continue }
            eligible.append(reconciled.message)
        }
        cache[channelID] = TimelineRules.merge(existing, with: eligible)
        for messageID in replacedMessageIDs.sorted() {
            eventRevision += 1
            messageRevisions[messageID] = eventRevision
        }
        for row in incoming {
            loadedRevisions[row.id] = eventRevision
            removeDeferredUpdate(for: row.id)
        }
    }

    private func showCachedMessages(in channelID: String) {
        messages = (cache[channelID] ?? []).map { embedFallback.applying(to: $0) }
        resolveMissingEmbeds()
    }

    private func resolveMissingEmbeds() {
        guard isConnected, embedFallbackTask == nil, let id = selectedChannelID,
              let request = embedFallback.nextRequest(in: cache[id] ?? []) else { return }
        let session = sessionID
        let requestID = UUID()
        embedFallbackRequestID = requestID
        embedFallbackTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.realtime.resumeMessages(channelID: request.channelID, afterID: request.afterID)
                try await Task.sleep(for: .seconds(15))
            } catch {
                if Task.isCancelled { return }
            }
            guard self.sessionID == session, self.embedFallbackRequestID == requestID else { return }
            self.embedFallback.failPendingRequest()
            self.embedFallbackTask = nil
            self.embedFallbackRequestID = nil
        }
    }

    private func receiveEmbedHTML(_ html: String) {
        guard let channelID = embedFallback.pendingChannelID, let baseURL = credential?.baseURL,
              channels.contains(where: { $0.id == channelID }) else { return }
        let records = HotwireImageParser.parse(html, baseURL: baseURL)
        let linkRecords = HotwireEmbedParser.parse(html, baseURL: baseURL)
        guard embedFallback.accept(records, linkRecords: linkRecords, currentMessages: cache[channelID] ?? []) else { return }
        embedFallbackTask?.cancel()
        embedFallbackTask = nil
        embedFallbackRequestID = nil
        if let selectedChannelID { showCachedMessages(in: selectedChannelID) }
    }

    private func resetEmbedFallback() {
        embedFallbackTask?.cancel()
        embedFallbackTask = nil
        embedFallbackRequestID = nil
        embedFallback.reset()
    }

    /// The server's REST read endpoint does not reset unread_count. Count after its cursor.
    private func accurateUnreadCounts(_ incoming: [Channel], api: APIClient, profileID: String) async throws -> [Channel] {
        var output = incoming
        let pending = incoming.indices.filter { index in
            let channel = incoming[index]
            return channel.unreadCount > 0 && (channel.latestMessageID ?? 0) > (channel.membership?.latestReadMessageID ?? 0)
        }
        try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            var iterator = pending.makeIterator()
            func add(_ index: Int) {
                let channel = incoming[index]
                group.addTask {
                    let count = try await api.fetchUnreadCount(channelID: channel.id, after: channel.membership?.latestReadMessageID ?? 0, excludingProfileID: profileID)
                    return (index, count)
                }
            }
            for _ in 0..<4 { if let index = iterator.next() { add(index) } }
            while let (index, count) = try await group.next() {
                output[index].membership?.unreadCount = count
                if let next = iterator.next() { add(next) }
            }
        }
        return output
    }

    private func updateSearchResults(with message: Message) {
        guard var results = searchResults, let index = results.firstIndex(where: { $0.id == message.id }) else { return }
        if message.isDeleted { results.remove(at: index) } else { results[index] = message }
        searchResults = results
    }

    private func applyMessageUpdate(_ message: Message, isCreatedEvent: Bool = false) {
        let id = message.channel.id
        guard let index = channels.firstIndex(where: { $0.id == id }) else { refresh(); return }
        eventRevision += 1
        messageRevisions[message.id] = eventRevision
        let cachedCopy = cache[id]?.first(where: { $0.id == message.id })
        var shouldInvalidateFallback = true
        if let cachedCopy {
            shouldInvalidateFallback = !sameRenderedContent(cachedCopy, message)
        } else if let searchCopy = searchResults?.first(where: { $0.id == message.id }) {
            shouldInvalidateFallback = !sameRenderedContent(searchCopy, message)
        }
        if shouldInvalidateFallback { embedFallback.invalidate(messageID: message.id) }
        let known = cachedCopy != nil
        if isCreatedEvent || known {
            cache[id] = TimelineRules.merge(cache[id] ?? [], with: [message])
            if isCreatedEvent { removeDeferredUpdate(for: message.id) }
        } else {
            recordDeferredUpdate(message, revision: eventRevision)
        }
        updateSearchResults(with: message)
        if selectedChannelID == id { showCachedMessages(in: id) }
        if isCreatedEvent {
            channels[index].latestMessageID = max(channels[index].latestMessageID ?? 0, message.id)
        }
        let isNew = isCreatedEvent && !known && seenEvents.insert(message.id).inserted
        let isReading = selectedChannelID == id && isReadingSelectedChannel
        if isNew {
            if message.profile.id != profile?.id && message.id > (channels[index].membership?.latestReadMessageID ?? 0) {
                channels[index].membership?.unreadCount += 1
            }
            if TimelineRules.shouldNotify(message: message, channel: channels[index], currentProfileID: profile?.id, isReadingChannel: isReading, target: notifications.target) {
                notifications.schedule(messageID: message.id, channelID: id, channelName: channels[index].name, sender: message.displayName, body: message.text)
            }
        }
        if isReading { Task { await markSelectedChannelRead(expectedChannelID: id) } }
    }

    private func receive(_ event: RealtimeEvent) {
        if event.name == "message_created" || event.name == "message_updated" {
            do {
                let message = try APIJSON.decoder().decode(Message.self, from: event.payload)
                applyMessageUpdate(message, isCreatedEvent: event.name == "message_created")
            } catch { errorMessage = "受信したメッセージを読み込めませんでした。再読み込みしてください。" }
        } else if ReactionRules.reactionEventNames.contains(event.name) {
            if let message = ReactionRules.message(fromReactionEventPayload: event.payload) {
                applyMessageUpdate(message)
            }
        } else if ["channels_updated", "subscribed", "channel_archived", "channel_unarchived", "member_joined", "member_leaved", "authority_updated"].contains(event.name) {
            refresh()
        } else if event.name == "profile_updated" {
            if let updated = try? APIJSON.decoder().decode(Profile.self, from: event.payload), updated.id == profile?.id { profile = updated }
        }
    }

    private func normalize(_ incoming: [Channel]) -> [Channel] {
        incoming.filter { !$0.archived && $0.membership?.authority != "invited" }.map { channel in
            TimelineRules.reconcileUnreadState(in: channel, previous: channels.first { $0.id == channel.id },
                                              cachedMessages: cache[channel.id] ?? [], currentProfileID: profile?.id)
        }
    }

    private func setConnectionState(_ state: RealtimeConnectionState) {
        isConnected = false
        if state != .connected { resetEmbedFallback() }
        switch state {
        case .connected: isConnected = true; connectionLabel = "接続済み"; refresh(); resolveMissingEmbeds()
        case .connecting: connectionLabel = "接続中…"
        case .reconnecting: connectionLabel = "再接続中…"
        case .disconnected: connectionLabel = "オフライン"
        case .failed(let detail): connectionLabel = "接続できません"; errorMessage = detail
        }
    }

    func clearError() { errorMessage = nil }

    func signOut() {
        do { try CredentialStore.delete() }
        catch { errorMessage = error.localizedDescription; return }
        resetSession()
    }

    private func resetSession() {
        closeSearch()
        resetEmbedFallback()
        sessionID = UUID(); selectionID = UUID(); signInAttemptID = UUID(); isSigningIn = false
        realtime.disconnect()
        notifications.resetSession()
        refreshTask?.cancel(); refreshTask = nil
        readTasks.values.forEach { $0.cancel() }; readTasks = [:]
        imageTasks.values.forEach { $0.cancel() }; imageTasks = [:]
        client = nil; credential = nil; channels = []; messages = []; cache = [:]; drafts = [:]; imagesByChannel = [:]; composerImages = []; confirmedTails = [:]
        pinnedChannelIDs = []
        pendingSends = [:]; seenEvents = []; messageRevisions = [:]; loadedRevisions = [:]; eventRevision = 0; reactionInFlight = []; profile = nil; selectedChannelID = nil
        deferredUpdates = [:]; deferredUpdateOrder = []
        draft = ""; channelSearch = ""; errorMessage = nil; unreadOnly = false
        isSignedIn = false; isSending = false; isLoadingMessages = false; isLoadingMore = false
    }
}
