import Foundation
import SwiftUI
#if DEBUG
import AVFoundation
#endif

enum AppTab: Hashable {
    case home, connections, settings, search
}

enum LibraryLoadState: Equatable {
    case loading
    case directory
    case ready
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    let pro: ProStore
    @Published private(set) var showingOnboarding = false
    private static let onboardingKey = "didFinishOnboarding"

    func finishOnboarding() {
        guard showingOnboarding else { return }
        scopedPreferences?.set(true, forKey: Self.onboardingKey)
        showingOnboarding = false
    }

    // An unread library must never be presented as an empty library.
    @Published private(set) var libraryLoadState: LibraryLoadState = .loading
    @Published var documents: [AudioDocument] = [] {
        didSet {
            cachedUnsavedPaths = nil
            invalidateLibrary()
            pruneSaveSummary()
            if backupHistoryUsesLibrary { indexBackupHistory() }
        }
    }
    @Published var folders: [AudioFolder] = [] { didSet { invalidateLibrary() } }
    @Published var candidates: [UUID: [MetadataCandidate]] = [:]
    @Published private(set) var appliedCandidates: [UUID: AppliedMetadataCandidate] = [:]
    @Published var lyricsCandidates: [UUID: [LRCLIBRecord]] = [:]
    @Published private(set) var retainedLyricsOffers: [UUID: AudioLyrics] = [:]
    @Published private(set) var lyricsNotices: [UUID: String] = [:]
    @Published var backupRecords: [BackupRecord] = [] {
        didSet {
            backupHistoryUsesLibrary = backupRecords.contains { $0.originalTags == nil && $0.writtenTags == nil }
            indexBackupHistory()
        }
    }
    @Published private(set) var backupHistory: BackupHistorySnapshot?
    private let historyIndex = BackupHistoryIndex()
    private var historyTask: Task<Void, Never>?
    private var backupHistoryUsesLibrary = false
    private var backupRefreshID: UUID?
    @Published private(set) var missingBackupAudioIDs: Set<UUID> = []
    @Published var deletionPlan: LocalDeletionPlan?
    @Published private(set) var saveSummary: SaveSummary?
    @Published private(set) var matchBatch: MatchBatch?
    private var frozenCompletedIDs: Set<UUID>?
    @Published private(set) var activeExportRequest: AudioExportRequest?
    @Published private(set) var exportFallback: AudioExportFallback?
    @Published var isShowingImportSources = false
    @Published var isShowingReview = false
    @Published private(set) var isPreparingDeletion = false
    @Published private(set) var isImportingLocalFiles = false
    @Published private(set) var localFilesRevision = 0
    @Published var apiKey = APIKeyStore.load()
    @Published var recognitionProvider: RecognitionProvider {
        didSet {
            if !Self.isUITesting {
                preferences.set(recognitionProvider.rawValue, forKey: "recognitionProvider")
            }
        }
    }
    private let scopedPreferences: UserDefaults?
    @Published private var preferredFilenamePolicy: SaveFilenamePolicy {
        didSet { scopedPreferences?.set(preferredFilenamePolicy.rawValue, forKey: "saveFilenamePolicy") }
    }
    // Keep the preference across a pending entitlement check or refund, but
    // never apply a previously selected rule to a free user's save.
    var saveFilenamePolicy: SaveFilenamePolicy {
        get { pro.isPro ? preferredFilenamePolicy : .keepOriginal }
        set {
            guard newValue == .keepOriginal || pro.require(.rename) else { return }
            preferredFilenamePolicy = newValue
        }
    }
    @Published var scrapeScope: ScrapeScope {
        didSet { scopedPreferences?.set(scrapeScope.rawValue, forKey: "scrapeScope") }
    }
    @Published var metadataApplicationPolicy: MetadataApplicationPolicy {
        didSet {
            if !Self.isUITesting, let data = try? JSONEncoder().encode(metadataApplicationPolicy) {
                preferences.set(data, forKey: "metadataApplicationPolicy")
            }
        }
    }
    @Published var lyricsSettings: LyricsFetchSettings {
        didSet {
            if let data = try? JSONEncoder().encode(lyricsSettings) {
                scopedPreferences?.set(data, forKey: "lyricsFetchSettings")
            }
        }
    }
    @Published var operation: String?
    @Published var currentFile = ""
    @Published var completedCount = 0
    @Published var totalCount = 0
    @Published var notice: String?
    @Published var selectedTab: AppTab = .home
    @Published var settingsNavigationPath = NavigationPath()

    private let fileStore: AudioFileStore
    private let recognition: MusicRecognitionService
    private let coverArt: CoverArtService
    private let lyricsService: LRCLIBService
    private let preferences: UserDefaults
    private var operationTask: Task<Void, Never>?
    private var persistenceTask: Task<Void, Never>?
    private var activeWrite: Task<Void, Never>?
    private var activityLease: LocalLibraryAccess.Lease?
    private var deletionLease: LocalLibraryAccess.Lease?
    private var deletionPreparationTask: Task<Void, Never>?
    private var exportPreparationTask: Task<Void, Never>?
    private var deletionRequestID: UUID?
    private var isDeletingLocalFiles = false
    private var pendingExternalCheck = false
    private var externalCheckTask: Task<Void, Never>?
    @Published private var isReconciling = false
    @Published private(set) var isCleaningHistory = false
    // Bound the entire pipeline, including decoding, metadata and artwork, per file.
    // This is an app resource limit, not a published Shazam service quota.
    private static let shazamRecognitionConcurrency = 3
    private static let lyricsFetchConcurrency = 2
    @Published private(set) var taskPhase: ActiveTaskPhase?
    @Published private(set) var activeTaskItems: [ActiveTaskItem] = []
    private var isLoadingLibrary = false
    private var canPersist = false
    private(set) var startupDirectory: LibraryDirectory?
    private var cachedUnsavedPaths: (files: Set<String>, directories: Set<String>)?
    private var cachedGroups: LibraryGroups?
    private(set) var revision: UInt64 = 0
    private var persistedRevision: UInt64?
    private var needsArtworkCollection = false

    private func invalidateLibrary() {
        cachedGroups = nil
        revision &+= 1
    }

    var groups: LibraryGroups {
        if let cachedGroups { return cachedGroups }
        let result = LibraryGroups(AudioLibrary(documents: documents, folders: folders),
                                   frozenCompletedIDs: frozenCompletedIDs)
        cachedGroups = result
        return result
    }

    func artworkBytes(_ reference: ArtworkReference) async throws -> Data {
        try await fileStore.readArtwork(reference).data
    }

    func lyricsContent(_ reference: LyricsReference) async throws -> AudioLyrics {
        try await fileStore.readLyrics(reference)
    }
    private struct PendingImport {
        var urls: [URL]
        let batchID: UUID?
        var completion: ((_ failures: [String], _ cancelled: Bool) -> Void)?
    }
    private var pendingLocalImports: [PendingImport] = []
    private(set) var activeImportBatchID: UUID?
    private let uiTestDirectory: URL?

    private static var isUITesting: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        false
        #endif
    }

    init(pro: ProStore? = nil,
         fileStore: AudioFileStore? = nil,
         recognition: MusicRecognitionService = MusicRecognitionService(),
         coverArt: CoverArtService = CoverArtService(),
         lyricsService: LRCLIBService? = nil,
         recognitionProvider: RecognitionProvider? = nil,
         preferences: UserDefaults = .standard) {
        self.pro = pro ?? ProStore(client: nil)
        self.preferences = preferences
        if !Self.isUITesting {
            scopedPreferences = preferences
        } else {
            // Relaunch tests opt in to their own per-library suite.
            scopedPreferences = ProcessInfo.processInfo.environment["MUSTAG_UI_TEST_LIBRARY_ID"]
                .flatMap(UUID.init(uuidString:)).flatMap { UserDefaults(suiteName: "MusTagUITests-" + $0.uuidString) }
        }
        preferredFilenamePolicy = scopedPreferences?.string(forKey: "saveFilenamePolicy")
            .flatMap(SaveFilenamePolicy.init(rawValue:)) ?? .keepOriginal
        scrapeScope = scopedPreferences?.string(forKey: "scrapeScope")
            .flatMap(ScrapeScope.init(rawValue:)) ?? .missingOnly
        if !Self.isUITesting, let data = preferences.data(forKey: "metadataApplicationPolicy"),
           let policy = try? JSONDecoder().decode(MetadataApplicationPolicy.self, from: data) {
            metadataApplicationPolicy = policy
        } else {
            metadataApplicationPolicy = MetadataApplicationPolicy()
        }
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #if DEBUG
        if !isRunningUnitTests, let scopedPreferences {
            self.pro.loadDebugMode(from: scopedPreferences)
        }
        #endif
        if let data = scopedPreferences?.data(forKey: "lyricsFetchSettings"),
           let decoded = try? JSONDecoder().decode(LyricsFetchSettings.self, from: data) {
            lyricsSettings = decoded
        } else if Self.isUITesting {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            lyricsSettings = LyricsFetchSettings(
                autoFetchDuringMatch: args.contains("--ui-testing-lrclib"),
                syncedOnly: args.contains("--ui-testing-lrclib-synced-only")
            )
            #else
            lyricsSettings = LyricsFetchSettings()
            #endif
        } else if isRunningUnitTests && lyricsService == nil {
            // Keep pre-existing unit tests offline unless they inject an LRCLIBService or opt in.
            lyricsSettings = LyricsFetchSettings(autoFetchDuringMatch: false, syncedOnly: false)
        } else {
            lyricsSettings = LyricsFetchSettings()
        }
        self.recognitionProvider = recognitionProvider
            ?? (Self.isUITesting ? nil : preferences.string(forKey: "recognitionProvider").flatMap(RecognitionProvider.init(rawValue:)))
            ?? .shazamKit
        #if DEBUG
        if Self.isUITesting && ProcessInfo.processInfo.arguments.contains("--ui-testing-lrclib") {
            self.lyricsService = LRCLIBService(session: CoverArtUITestSupport.session(), minimumRequestInterval: 0)
        } else {
            self.lyricsService = lyricsService ?? LRCLIBService()
        }
        if Self.isUITesting && ProcessInfo.processInfo.arguments.contains("--ui-testing-shazam") {
            let session = CoverArtUITestSupport.session()
            let hasAlbumConflict = ProcessInfo.processInfo.arguments.contains("--ui-testing-shazam-album-conflict")
            self.recognition = MusicRecognitionService(session: session,
                shazamProvider: { url in
                    if ProcessInfo.processInfo.arguments.contains("--ui-testing-live-match"),
                       url.lastPathComponent == "Nested Track.m4a" {
                        try await Task.sleep(for: .seconds(5))
                        throw URLError(.timedOut)
                    }
                    if ProcessInfo.processInfo.arguments.contains("--ui-testing-pending-match") {
                        try await Task.sleep(for: .seconds(90))
                    }
                    return [CoverArtUITestSupport.shazamResult()]
                },
                appleMusicProvider: { _ in
                    var song = CoverArtUITestSupport.appleMusicSong()
                    if hasAlbumConflict { song.albumTitle = "Different catalog album" }
                    return song
                })
            self.coverArt = CoverArtService(session: session)
            self.recognitionProvider = .shazamKit
        } else if Self.isUITesting && ProcessInfo.processInfo.arguments.contains("--ui-testing-auto-match") {
            let session = CoverArtUITestSupport.session()
            self.recognition = MusicRecognitionService(session: session, minimumAcoustIDInterval: 0, fingerprintProvider: { _ in ("ui-test-fingerprint", 120) })
            self.coverArt = CoverArtService(session: session)
            self.recognitionProvider = .acoustID
        } else if Self.isUITesting && ProcessInfo.processInfo.arguments.contains("--ui-testing-with-cover") {
            let session = CoverArtUITestSupport.session()
            self.recognition = MusicRecognitionService(session: session)
            self.coverArt = CoverArtService(session: session)
        } else {
            self.recognition = recognition
            self.coverArt = coverArt
        }
        #else
        self.recognition = recognition
        self.coverArt = coverArt
        self.lyricsService = lyricsService ?? LRCLIBService()
        #endif
        if let fileStore {
            self.fileStore = fileStore
            uiTestDirectory = nil
        } else if Self.isUITesting {
            // A test may reuse its isolated library across process launches.
            let libraryID = ProcessInfo.processInfo.environment["MUSTAG_UI_TEST_LIBRARY_ID"]
                .flatMap(UUID.init(uuidString:)) ?? UUID()
            var temporary = FileManager.default.temporaryDirectory
            #if DEBUG && targetEnvironment(simulator)
            // The UI test runner can edit its own isolated fixture while MusTag is backgrounded.
            if let path = ProcessInfo.processInfo.environment["MUSTAG_UI_TEST_TEMP_DIRECTORY"] {
                temporary = URL(fileURLWithPath: path, isDirectory: true)
            }
            #endif
            let directory = temporary.appendingPathComponent("MusTagUITests-\(libraryID.uuidString)", isDirectory: true)
            self.fileStore = AudioFileStore(codec: NativeMetadataCodec(), storageDirectory: directory)
            uiTestDirectory = directory
            apiKey = ""
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-auto-match") { apiKey = "ui-test-key" }
            #endif
        } else {
            self.fileStore = AudioFileStore(codec: NativeMetadataCodec())
            uiTestDirectory = nil
        }
    }

    var isWorking: Bool { operation != nil || isPreparingDeletion || deletionPlan != nil || isReconciling || isCleaningHistory }
    var localLibraryDirectory: URL { fileStore.libraryDirectory }
    var canDeleteLocalFiles: Bool { libraryLoadState == .ready && !isWorking && deletionLease == nil }
    var canExportLocalFiles: Bool { libraryLoadState == .ready && !isWorking && deletionLease == nil }
    var canCancelOperation: Bool { operation != nil && !isDeletingLocalFiles }
    var exportableSavedDocuments: [AudioDocument] {
        guard let summary = saveSummary else { return [] }
        return AudioExportEligibility.exportableDocuments(forOrderedIDs: summary.savedIDs, in: documents)
    }

    func enqueueLocalImports(_ urls: [URL], downloadBatchID: UUID? = nil,
                             onCompletion: ((_ failures: [String], _ cancelled: Bool) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        // Coalesce Wi-Fi arrivals, but keep download results scoped to their own batch.
        if downloadBatchID == nil, onCompletion == nil, let last = pendingLocalImports.indices.last,
           pendingLocalImports[last].batchID == nil, pendingLocalImports[last].completion == nil {
            pendingLocalImports[last].urls.append(contentsOf: urls)
        } else {
            pendingLocalImports.append(PendingImport(urls: urls, batchID: downloadBatchID, completion: onCompletion))
        }
        isImportingLocalFiles = true
        drainLocalImports()
    }

    func isImportingDownload(_ batchID: UUID) -> Bool {
        activeImportBatchID == batchID || pendingLocalImports.contains { $0.batchID == batchID }
    }

    private func finishLocalImportsIfQueueEmpty() {
        if pendingLocalImports.isEmpty { isImportingLocalFiles = false }
    }

    private func drainLocalImports() {
        guard canPersist, !isWorking, !pendingLocalImports.isEmpty else { return }
        var next = pendingLocalImports.removeFirst()
        next.urls = Array(Set(next.urls))
        importFiles(next)
    }
    var hasAPIKey: Bool { !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var recognitionHint: String {
        recognitionProvider == .shazamKit
            ? L10n.text("ShazamKit · a unique match fills the draft; review before saving",
                        "ShazamKit · 唯一匹配填入草稿，预览后保存")
            : L10n.text("AcoustID · fixed 90% threshold; review drafts before saving",
                        "AcoustID · 固定 90% 门槛，草稿预览后保存")
    }
    var changedDocuments: [AudioDocument] { documents.filter(\.hasChanges) }
    var standaloneDocuments: [AudioDocument] {
        groups.standalone.documents
    }

    func documents(in folder: AudioFolder) -> [AudioDocument] {
        groups.byFolder[folder.id]?.documents ?? []
    }

    func load() async {
        guard libraryLoadState != .ready, !isLoadingLibrary else { return }
        canPersist = false
        startupDirectory = nil
        isLoadingLibrary = true
        libraryLoadState = .loading
        defer { isLoadingLibrary = false }
        do {
            let lease = await LocalLibraryAccess.shared.exclusiveLeaseWhenIdle(localLibraryDirectory)
            defer { lease.release() }
            let startup = try await fileStore.startupSnapshot()
            let loaded = try await fileStore.loadLibrary(from: startup)
            pendingExternalCheck = false
            let checked = try await fileStore.reconcileExternalRemovals(in: loaded)
            var maintenanceWarning = checked.historyWarning
            do { try await fileStore.sweepInterruptedFiles(holding: lease) }
            catch {
                maintenanceWarning = [maintenanceWarning, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
            }
            var library = checked.library
            let directory = checked.changed ? LibraryDirectory(library) : startup.directory
            if let directory, !directory.folders.isEmpty || directory.standalone.files > 0 {
                startupDirectory = directory
                folders = directory.folders
                libraryLoadState = .directory
            }
            #if DEBUG
            if Self.isUITesting, uiTestDirectory != nil,
               ProcessInfo.processInfo.arguments.contains("--ui-testing-delay-library-load") {
                try await Task.sleep(for: .seconds(8))
            }
            #endif
            var seeded = false
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing-with-folders"),
               let directory = uiTestDirectory {
                seeded = true
                let fixture = try Self.makeUITestAudio(in: directory)
                let music = directory.appendingPathComponent("Music Folder", isDirectory: true)
                let nested = music.appendingPathComponent("Disc 2", isDirectory: true)
                let other = directory.appendingPathComponent("Other Folder", isDirectory: true)
                let empty = directory.appendingPathComponent("Empty Folder", isDirectory: true)
                for folder in [nested, other, empty] {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                }
                for (folder, name) in [(music, "Folder Track"), (nested, "Nested Track"), (other, "Other Track")] {
                    let url = folder.appendingPathComponent(name).appendingPathExtension("m4a")
                    try FileManager.default.copyItem(at: fixture, to: url)
                    try NativeMetadataCodec().write(AudioTags(title: name, artist: "Test artist"), to: url)
                    if name == "Folder Track", ProcessInfo.processInfo.arguments.contains("--ui-testing-with-complete-tags") {
                        try CoverArtUITestSupport.writeCompleteMetadata(to: url, title: name)
                    }
                }
                let result = try await fileStore.importFiles(from: [fixture, music, other, empty])
                library.documents = result.documents
                library.folders = result.folders
                if !result.failures.isEmpty { throw MusTagError.message(result.failures.joined(separator: "\n")) }
            } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-review-batch"),
                      let directory = uiTestDirectory {
                seeded = true
                let source = try Self.makeUITestAudio(in: directory)
                library.documents = try await CoverArtUITestSupport.reviewBatch(from: source, store: fileStore)
            } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-with-bulk-audio"),
                      let directory = uiTestDirectory {
                seeded = true
                let fixture = try Self.makeUITestAudio(in: directory)
                let downloaded = fileStore.libraryDirectory.appendingPathComponent("Bulk Downloads", isDirectory: true)
                try await Task.detached {
                    try FileManager.default.createDirectory(at: downloaded, withIntermediateDirectories: true)
                    for index in 0..<600 {
                        try FileManager.default.copyItem(at: fixture, to: downloaded.appendingPathComponent("Track-\(index).m4a"))
                    }
                }.value
                enqueueLocalImports([downloaded])
            } else if ProcessInfo.processInfo.arguments.contains("--ui-testing-with-audio"),
               let directory = uiTestDirectory {
                seeded = true
                let fixture = try Self.makeUITestAudio(in: directory)
                let result = try await fileStore.importFiles(from: [fixture])
                library.documents = result.documents
                if !result.failures.isEmpty { throw MusTagError.message(result.failures.joined(separator: "\n")) }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-backup-history"), var doc = library.documents.first {
                    doc.draft.title = "Earlier edit"
                    let (_, earlier) = try await fileStore.save(doc)
                    doc = try await fileStore.restore(earlier)
                    doc.draft.artist = "周杰伦"
                    doc.draft.year = "2003"
                    doc.draft.title = "Live recording from the evening concert"
                    let (saved, record) = try await fileStore.save(doc)
                    if ProcessInfo.processInfo.arguments.contains("--ui-testing-damaged-undo") {
                        // Exercise the on-disk reader and the real refusal UI.
                        let journal = directory.appendingPathComponent("backups.json")
                        guard var rows = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? [[String: Any]],
                              let index = rows.firstIndex(where: { $0["id"] as? String == record.id.uuidString })
                        else { throw MusTagError.message("Missing UI test save record") }
                        rows[index].removeValue(forKey: "backupHash")
                        try JSONSerialization.data(withJSONObject: rows).write(to: journal, options: .atomic)
                    }
                    doc = saved
                    doc.draft.album = "Unsaved album"
                    library.documents = [doc]
                }
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-with-cover"), let document = library.documents.first {
                    candidates[document.id] = [CoverArtUITestSupport.candidate(tags: document.original)]
                }
            }
            #endif
            if seeded {
                try await fileStore.persistLibrary(library)
            }
            let snapshot = library
            let groups = await Task.detached { LibraryGroups(snapshot) }.value
            documents = library.documents
            folders = library.folders
            cachedGroups = groups
            startupDirectory = nil
            persistedRevision = revision
            canPersist = true
            // Decide once, only after a successful read. A previously emptied library
            // has an index too, and deleting the last song must not restart the guide.
            if startup.directory == nil, documents.isEmpty, folders.isEmpty, maintenanceWarning == nil,
               scopedPreferences?.bool(forKey: Self.onboardingKey) == false {
                showingOnboarding = !Self.isUITesting || ProcessInfo.processInfo.arguments.contains("--ui-testing-onboarding")
            }
            libraryLoadState = .ready
            if checked.changed {
                localFilesRevision += 1
                notice = cleanupNotice(checked)
            }
            if let maintenanceWarning {
                notice = [notice, maintenanceWarning].compactMap { $0 }.joined(separator: "\n")
            }
            lease.release()
            drainLocalImports()
            await refreshBackups()
            startPendingExternalCheck()
        } catch {
            startupDirectory = nil
            libraryLoadState = .failed(error.localizedDescription)
        }
    }

    func checkForExternalRemovals() {
        pendingExternalCheck = true
        startPendingExternalCheck()
    }

    private func startPendingExternalCheck() {
        guard pendingExternalCheck, libraryLoadState == .ready, !isWorking, externalCheckTask == nil else { return }
        let access = LocalLibraryAccess.shared
        guard let lease = try? access.acquire(localLibraryDirectory, deleting: true) else {
            externalCheckTask = Task {
                await access.waitUntilIdle(localLibraryDirectory)
                externalCheckTask = nil
                startPendingExternalCheck()
            }
            return
        }
        pendingExternalCheck = false
        isReconciling = true
        externalCheckTask = Task {
            defer {
                lease.release()
                externalCheckTask = nil
                isReconciling = false
                if persistedRevision != revision || needsArtworkCollection { schedulePersistence() }
                drainLocalImports()
                startPendingExternalCheck()
            }
            do {
                let checked = try await fileStore.reconcileExternalRemovals(in: AudioLibrary(documents: documents, folders: folders))
                if checked.changed {
                    applyDeletedLibrary(checked.library)
                    persistedRevision = revision
                    needsArtworkCollection = false
                    notice = cleanupNotice(checked)
                }
                if let warning = checked.historyWarning { notice = warning }
                await refreshBackups()
            } catch { notice = error.localizedDescription }
        }
    }

    private func cleanupNotice(_ result: AudioFileStore.Reconciliation) -> String {
        var message = L10n.text("Removed missing audio files from the library: \(result.removedFiles).",
                                "已自动清理 \(result.removedFiles) 个被外部移除的音频文件。")
        if result.removedFolders > 0 {
            message += L10n.text(" Folders removed: \(result.removedFolders).", "同时移除了 \(result.removedFolders) 个文件夹条目。")
        }
        if result.removedDrafts > 0 {
            message += L10n.text(" Unsaved drafts discarded: \(result.removedDrafts).", "已清除 \(result.removedDrafts) 份未保存的草稿。")
        }
        return message
    }

    func document(_ id: UUID) -> AudioDocument? {
        documents.first { $0.id == id }
    }

    func pendingSharedAudio() async throws -> [LocalFileEntry] {
        try await fileStore.pendingSharedAudio(in: documents)
    }

    func localFiles(in directory: URL) async throws -> [LocalFileEntry] {
        try await fileStore.localFiles(in: directory)
    }

    /// Resolve model IDs to owned paths before presenting a snapshot for confirmation.
    func prepareDeletion(documentIDs: Set<UUID> = [], folderIDs: Set<String> = [], urls: [URL] = []) {
        guard canDeleteLocalFiles else { return }
        guard !urls.isEmpty || !documentIDs.isEmpty || !folderIDs.isEmpty else { return }
        dismissSaveSummary()
        exportPreparationTask?.cancel()
        exportPreparationTask = nil
        do { deletionLease = try LocalLibraryAccess.shared.acquire(localLibraryDirectory, deleting: true) }
        catch { notice = error.localizedDescription; return }
        notice = nil
        taskPhase = .checking
        isPreparingDeletion = true
        let requestID = UUID()
        deletionRequestID = requestID
        deletionPreparationTask = Task {
            do {
                try await fileStore.persistLibrary(AudioLibrary(documents: documents, folders: folders))
                let plan = try await withFileProgress(.checking, requestID: requestID) { progress in
                    try await self.fileStore.prepareDeletion(urls: urls, documentIDs: documentIDs, folderIDs: folderIDs, progress: progress)
                }
                guard deletionRequestID == requestID, !Task.isCancelled else { return }
                isPreparingDeletion = false
                taskPhase = nil
                activeTaskItems = []
                deletionPlan = plan
            } catch {
                guard deletionRequestID == requestID else { return }
                cancelDeletion()
                if !(error is CancellationError) { notice = error.localizedDescription }
            }
        }
    }

    func cancelDeletion() {
        guard !isDeletingLocalFiles else { return }
        deletionRequestID = nil
        deletionPreparationTask?.cancel()
        deletionPreparationTask = nil
        deletionPlan = nil
        isPreparingDeletion = false
        if taskPhase == .checking {
            taskPhase = nil
            activeTaskItems = []
        }
        deletionLease?.release()
        deletionLease = nil
        schedulePersistence()
        drainLocalImports()
        startPendingExternalCheck()
    }

    func confirmDeletion() {
        guard let plan = deletionPlan, deletionLease != nil, operation == nil, !isPreparingDeletion else { return }
        deletionPlan = nil
        deletionRequestID = nil
        deletionPreparationTask = nil
        isDeletingLocalFiles = true
        persistenceTask?.cancel()
        notice = nil
        taskPhase = .deleting
        operation = ActiveTaskPhase.deleting.title
        totalCount = plan.fileCount + plan.folderCount
        completedCount = 0
        runOperation { [self] in
            defer {
                isDeletingLocalFiles = false
                deletionLease?.release()
                deletionLease = nil
                finish()
            }
            do {
                // Flush current drafts once; scene/debounce writes are blocked until
                // the resulting library has replaced the in-memory snapshot.
                try await fileStore.persistLibrary(AudioLibrary(documents: documents, folders: folders))
                let result = try await withFileProgress(.deleting) { progress in
                    try await self.fileStore.deleteLocalFiles(plan, progress: progress)
                }
                activeTaskItems = []
                applyDeletedLibrary(result.library)
                completedCount = result.deletedFileCount + result.deletedFolderCount
                let deletedURLs = Set(result.deletedPaths.map { localLibraryDirectory.appendingPathComponent($0).standardizedFileURL })
                for index in pendingLocalImports.indices {
                    pendingLocalImports[index].urls.removeAll { url in
                        let path = url.standardizedFileURL.pathComponents
                        return deletedURLs.contains { path.starts(with: $0.pathComponents) }
                    }
                }
                for request in pendingLocalImports where request.urls.isEmpty {
                    request.completion?([], true)
                }
                pendingLocalImports.removeAll { $0.urls.isEmpty }
                finishLocalImportsIfQueueEmpty()
                await refreshBackups()
                notice = L10n.text(
                    "Deleted \(result.deletedFileCount) files and \(result.deletedFolderCount) folders.",
                    "已删除 \(result.deletedFileCount) 个文件、\(result.deletedFolderCount) 个文件夹。")
                if !result.failures.isEmpty {
                    notice! += "\n" + L10n.text("Some items were kept:", "以下项目未删除：") + "\n" + result.failures.prefix(8).joined(separator: "\n")
                }
            } catch {
                let failure = error.localizedDescription
                // Recover an interrupted index update before allowing any further
                // persistence; an old UI snapshot must never restore deleted rows.
                do {
                    applyDeletedLibrary(try await fileStore.loadLibrary())
                    await refreshBackups()
                    notice = failure
                } catch {
                    canPersist = false
                    libraryLoadState = .failed(error.localizedDescription)
                    notice = failure
                }
            }
        }
    }

    private func applyDeletedLibrary(_ library: AudioLibrary) {
        dismissMatchBatch()
        documents = library.documents
        folders = library.folders
        let retained = Set(documents.map(\.id))
        candidates = candidates.filter { retained.contains($0.key) }
        appliedCandidates = appliedCandidates.filter { retained.contains($0.key) }
        lyricsCandidates = lyricsCandidates.filter { retained.contains($0.key) }
        retainedLyricsOffers = retainedLyricsOffers.filter { retained.contains($0.key) }
        lyricsNotices = lyricsNotices.filter { retained.contains($0.key) }
        localFilesRevision += 1
    }

    func updateDraft(_ tags: AudioTags, for id: UUID) {
        guard !isWorking, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].draft = tags
        if !documents[index].hasChanges { finishBatchReview(for: id) }
        documents[index].error = nil
        appliedCandidates.removeValue(forKey: id)
        schedulePersistence()
    }

    func useCandidate(_ candidate: MetadataCandidate, for id: UUID,
                      useAllMatchedInfo: Bool = false) {
        guard !isWorking, let document = document(id) else { return }
        guard begin(.readingMatch, total: 1) else { return }
        var policy = metadataApplicationPolicy
        // An explicit tag override must not re-enable network requests.
        if useAllMatchedInfo { policy.mode = .preferMatch }
        currentFile = document.fileName
        activeTaskItems = [ActiveTaskItem(id: id.uuidString, fileName: currentFile, phase: .readingMatch)]
        runOperation { [self] in
            defer { finish() }
            do {
                notice = try await applyCandidate(candidate, to: document, policy: policy)
                if let batch = matchBatch, batch.issue(for: id) != nil, let after = self.document(id) {
                    batch.recordMatch(before: document, after: after, hasWarning: notice != nil)
                }
                completedCount = 1
            } catch is CancellationError { }
            catch {
                setScrapeStatus(.failed, for: id)
                if let batch = matchBatch, batch.issue(for: id) != nil { batch.record(.failed, id: id) }
                setError(error.localizedDescription, for: id)
                notice = error.localizedDescription
            }
            // begin() cancels the debounce for earlier manual edits. Keep those
            // edits durable even if loading this candidate fails or is cancelled.
            await persistNow()
        }
    }

    /// Prepare the complete selection before changing the draft, so cancellation is atomic per file.
    private func applyCandidate(_ candidate: MetadataCandidate, to document: AudioDocument,
                                policy: MetadataApplicationPolicy) async throws -> String? {
        setRecognitionPhase(.readingMatch, for: document.id)
        try Task.checkCancellation()
        let (tags, retainedFields) = policy.apply(candidate.tags, to: document.original)
        let keepPickedCover = document.hasArtworkChanges && document.draftArtworkSource == .files
        var artwork = keepPickedCover ? document.draftArtwork : document.originalArtwork
        var artworkSource: DraftArtworkSource? = keepPickedCover ? .files : nil
        var retainedArtwork = false
        var coverNotice: String?
        if !keepPickedCover, policy.downloadMatchedCovers,
           candidate.artworkURL != nil || candidate.source == .shazamKit {
            setRecognitionPhase(.downloadingCover, for: document.id)
            do {
                let downloaded: AudioArtwork?
                if let url = candidate.artworkURL {
                    downloaded = try await coverArt.shazamCover(url: url)
                } else {
                    downloaded = nil
                }
                if let downloaded {
                    if policy.protects(.artwork), let original = document.originalArtwork, original.byteCount > 0 {
                        retainedArtwork = original.byteCount != downloaded.data.count
                            || original.digest != ArtworkReference(downloaded).digest
                    } else {
                        artwork = try await fileStore.storeArtwork(downloaded)
                        if artwork != document.originalArtwork {
                            artworkSource = candidate.appleMusicMetadata?.artworkURL == candidate.artworkURL
                                ? .appleMusic : .shazam
                        }
                    }
                } else {
                    coverNotice = L10n.text(
                        "This match has no cover. The draft keeps the file's original cover.",
                        "此匹配暂无封面。草稿保留原文件的封面。")
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                coverNotice = L10n.text(
                    "Cover download failed. The draft keeps the file's original cover. Select the match again to retry.\n",
                    "封面下载失败。草稿保留原文件的封面。可再次选择此匹配重试。\n") + error.localizedDescription
            }
        }
        try Task.checkCancellation()
        var lyricsRef = document.draftLyrics
        var retainedLyrics = false
        var retainedOffer: AudioLyrics? = nil
        var ambiguousLyrics: [LRCLIBRecord]? = nil
        var lyricsNotice: String? = nil
        var lyricsErrorNotice: String? = nil
        if lyricsSettings.autoFetchDuringMatch && document.lyricsIndexed == true {
            let query = LRCLIBQuery(title: tags.title, artist: tags.artist, album: tags.album, duration: document.duration)
            if query.canAutoLookup {
                setRecognitionPhase(.fetchingLyrics, for: document.id)
                do {
                    let result = try await lyricsService.lookup(query, syncedOnly: lyricsSettings.syncedOnly)
                    try Task.checkCancellation()
                    switch result {
                    case .matched(let matchedLyrics, _):
                        let existing = document.draftLyrics ?? document.originalLyrics
                        var existingLyrics: AudioLyrics?
                        if let existing { existingLyrics = try await fileStore.readLyrics(existing) }
                        if policy.shouldApply(lyrics: matchedLyrics, over: existingLyrics) {
                            lyricsRef = try await fileStore.storeLyrics(matchedLyrics)
                        } else {
                            retainedLyrics = true
                            retainedOffer = matchedLyrics
                            lyricsNotice = L10n.text("Kept original lyrics under your match write rules.",
                                                     "已按匹配写入规则保留原歌词。")
                        }
                    case .instrumental:
                        lyricsNotice = L10n.text("LRCLIB marked this track as instrumental (no lyrics).",
                                                 "LRCLIB 标记此曲为纯音乐（无歌词）。")
                    case .plainOnlySkipped:
                        lyricsNotice = L10n.text("LRCLIB only had plain lyrics; skipped because Synced lyrics only is enabled.",
                                                 "LRCLIB 仅找到纯文本歌词，已按「仅获取同步歌词」设置跳过。")
                    case .ambiguous(let records):
                        ambiguousLyrics = records
                        lyricsNotice = L10n.text("LRCLIB found multiple lyrics versions. Search lyrics in track details to choose one.",
                                                 "LRCLIB 找到多个歌词版本，可在单曲详情中搜索并选择。")
                    case .notFound:
                        lyricsNotice = L10n.text("No matching lyrics found on LRCLIB.",
                                                 "未在 LRCLIB 找到匹配歌词。")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    lyricsErrorNotice = L10n.text(
                        "Lyrics lookup failed. Tags and cover were kept.\n",
                        "歌词获取失败，已保留匹配的标签和封面。\n") + error.localizedDescription
                }
            }
        }
        try Task.checkCancellation()
        let notices = [candidate.supplementationNotice, coverNotice, lyricsErrorNotice].compactMap { $0 }
        let selectionNotice = notices.isEmpty ? nil : notices.joined(separator: "\n")
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            documents[index].draft = tags
            documents[index].draftArtwork = artwork
            documents[index].draftArtworkSource = artworkSource
            documents[index].draftLyrics = lyricsRef
            documents[index].draftScrapeStatus = .matched
            if candidate.source == .shazamKit {
                documents[index].draftShazamAttribution = ShazamAttribution(
                    title: candidate.tags.title, artist: candidate.tags.artist, appleMusicURL: candidate.appleMusicURL,
                    metadata: candidate.shazamMetadata, appleMusicMetadata: candidate.appleMusicMetadata)
            }
            // If the rule leaves no file changes to save, remember this match across draft discards.
            if !documents[index].hasChanges {
                documents[index].originalScrapeStatus = .matched
            }
            documents[index].error = selectionNotice
            if let ambiguousLyrics { lyricsCandidates[document.id] = ambiguousLyrics }
            else { lyricsCandidates.removeValue(forKey: document.id) }
            if let retainedOffer { retainedLyricsOffers[document.id] = retainedOffer }
            else { retainedLyricsOffers.removeValue(forKey: document.id) }
            if let lyricsNotice { lyricsNotices[document.id] = lyricsNotice }
            else { lyricsNotices.removeValue(forKey: document.id) }
            appliedCandidates[document.id] = AppliedMetadataCandidate(
                id: candidate.id, retainedFields: retainedFields,
                retainedArtwork: retainedArtwork, retainedLyrics: retainedLyrics)
        }
        return selectionNotice
    }

    func discardChanges(for id: UUID) {
        discardChanges(for: [id])
    }

    func discardChanges(for ids: Set<UUID>) {
        guard !isWorking, !ids.isEmpty else { return }
        var changed = false
        for index in documents.indices where ids.contains(documents[index].id) {
            let id = documents[index].id
            documents[index].draft = documents[index].original
            documents[index].draftArtwork = documents[index].originalArtwork
            documents[index].draftArtworkSource = nil
            documents[index].draftLyrics = documents[index].originalLyrics
            documents[index].draftShazamAttribution = documents[index].originalShazamAttribution
            documents[index].draftScrapeStatus = documents[index].effectiveOriginalScrapeStatus
            finishBatchReview(for: id)
            documents[index].error = nil
            appliedCandidates.removeValue(forKey: id)
            lyricsCandidates.removeValue(forKey: id)
            retainedLyricsOffers.removeValue(forKey: id)
            lyricsNotices.removeValue(forKey: id)
            changed = true
        }
        if changed { schedulePersistence() }
    }

    func revertField(_ field: TagField, for id: UUID) {
        guard !isWorking, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        let originalValue = field.value(in: documents[index].original)
        guard field.value(in: documents[index].draft) != originalValue else { return }
        field.set(originalValue, in: &documents[index].draft)
        documents[index].error = nil
        appliedCandidates.removeValue(forKey: id)
        if !documents[index].hasChanges {
            documents[index].draftShazamAttribution = documents[index].originalShazamAttribution
            documents[index].draftScrapeStatus = documents[index].effectiveOriginalScrapeStatus
            finishBatchReview(for: id)
        }
        schedulePersistence()
    }

    func importCover(from url: URL, for id: UUID) {
        guard !isWorking, document(id) != nil, begin(.importing, total: 1) else { return }
        currentFile = url.lastPathComponent
        runOperation { [self] in
            defer { finish() }
            do {
                let cover = try await coverArt.localCover(url: url)
                try Task.checkCancellation()
                let reference = try await fileStore.storeArtwork(cover)
                try Task.checkCancellation()
                if let index = documents.firstIndex(where: { $0.id == id }) {
                    setDraftArtwork(reference, source: .files, at: index)
                    completedCount = 1
                }
            } catch is CancellationError { }
            catch { notice = error.localizedDescription }
            await persistNow()
        }
    }

    func resetArtwork(for id: UUID) {
        guard !isWorking, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        setDraftArtwork(documents[index].originalArtwork, source: nil, at: index)
        schedulePersistence()
    }

    private func setDraftArtwork(_ artwork: ArtworkReference?, source: DraftArtworkSource?, at index: Int) {
        let id = documents[index].id
        documents[index].draftArtwork = artwork
        documents[index].draftArtworkSource = documents[index].hasArtworkChanges ? source : nil
        appliedCandidates.removeValue(forKey: id)
        if !documents[index].hasChanges {
            documents[index].draftShazamAttribution = documents[index].originalShazamAttribution
            documents[index].draftScrapeStatus = documents[index].effectiveOriginalScrapeStatus
            finishBatchReview(for: id)
        }
    }

    func updateDraftLyrics(_ lyrics: AudioLyrics?, for id: UUID) async throws {
        guard !isWorking else { return }
        let reference: LyricsReference?
        if let lyrics {
            reference = try await fileStore.storeLyrics(lyrics)
        } else {
            reference = nil
        }
        guard !isWorking, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].draftLyrics = reference
        documents[index].error = nil
        retainedLyricsOffers.removeValue(forKey: id)
        lyricsNotices.removeValue(forKey: id)
        if !documents[index].hasChanges {
            documents[index].draftShazamAttribution = documents[index].originalShazamAttribution
            documents[index].draftScrapeStatus = documents[index].effectiveOriginalScrapeStatus
            finishBatchReview(for: id)
        }
        schedulePersistence()
    }

    func applyRetainedLyrics(for id: UUID) {
        guard !isWorking, let offer = retainedLyricsOffers[id] else { return }
        Task {
            do {
                try await updateDraftLyrics(offer, for: id)
                if let applied = appliedCandidates[id] {
                    appliedCandidates[id] = AppliedMetadataCandidate(
                        id: applied.id, retainedFields: applied.retainedFields,
                        retainedArtwork: applied.retainedArtwork, retainedLyrics: false)
                }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    func resetLyrics(for id: UUID) {
        guard !isWorking, let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].draftLyrics = documents[index].originalLyrics
        retainedLyricsOffers.removeValue(forKey: id)
        lyricsNotices.removeValue(forKey: id)
        if !documents[index].hasChanges {
            documents[index].draftShazamAttribution = documents[index].originalShazamAttribution
            documents[index].draftScrapeStatus = documents[index].effectiveOriginalScrapeStatus
            finishBatchReview(for: id)
        }
        schedulePersistence()
    }

    func searchLyrics(keyword: String? = nil, trackName: String? = nil,
                      artistName: String? = nil, albumName: String? = nil) async throws -> [LRCLIBRecord] {
        try await lyricsService.search(keyword: keyword, trackName: trackName,
                                       artistName: artistName, albumName: albumName)
    }

    func fetchLyrics(_ ids: Set<UUID>, respectScrapeScope: Bool = false) {
        guard !isWorking else { return }
        let targets = documents.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        guard targets.count == 1 || pro.require(.batchEdit) else { return }
        let scope: ScrapeScope = respectScrapeScope ? scrapeScope : .all
        let policy = metadataApplicationPolicy
        let syncedOnly = lyricsSettings.syncedOnly
        let isSingleManual = !respectScrapeScope && targets.count == 1

        var items: [AudioDocument] = []
        var skippedExisting = 0
        var skippedMissingMeta = 0
        for doc in targets {
            let query = LRCLIBQuery(title: doc.draft.title, artist: doc.draft.artist, album: doc.draft.album, duration: doc.duration)
            guard query.canAutoLookup else {
                skippedMissingMeta += 1
                continue
            }
            if !policy.needsLyricsFetch(for: doc.draftLyrics, scope: scope) {
                skippedExisting += 1
                continue
            }
            items.append(doc)
        }

        guard !items.isEmpty else {
            completedCount = 0
            totalCount = 0
            if isSingleManual, skippedMissingMeta > 0 {
                notice = L10n.text(
                    "Add both title and artist before matching lyrics on LRCLIB.",
                    "请先填写歌名和艺术家，再通过 LRCLIB 匹配歌词。")
            } else {
                var lines: [String] = []
                if skippedExisting > 0 {
                    lines.append(L10n.text("Skipped (lyrics already present): \(skippedExisting)",
                                           "已跳过（已有歌词）：\(skippedExisting)"))
                }
                if skippedMissingMeta > 0 {
                    lines.append(L10n.text("Skipped (missing title or artist): \(skippedMissingMeta)",
                                           "已跳过（缺少歌名或艺术家）：\(skippedMissingMeta)"))
                }
                if skippedExisting > 0 {
                    lines.append(L10n.text(
                        "To re-fetch lyrics for all tracks, change the scraping scope in Settings or open a track's details.",
                        "如需重新获取全部曲目的歌词，可在「设置」中调整刮削范围，或进入单曲详情页单独匹配。"))
                }
                notice = lines.joined(separator: "\n")
            }
            return
        }

        guard begin(.fetchingLyrics, total: items.count) else { return }
        runOperation { [self] in
            defer { finish() }
            var syncedApplied = 0
            var plainApplied = 0
            var retainedCount = 0
            var instrumentalCount = 0
            var ambiguousCount = 0
            var plainOnlySkippedCount = 0
            var notFoundCount = 0
            var failures: [String] = []
            var stopped = false

            await withTaskGroup(of: LyricsFetchOutcome.self) { group in
                var nextIndex = 0
                for item in items.prefix(Self.lyricsFetchConcurrency) {
                    guard group.addTaskUnlessCancelled(operation: {
                        await self.fetchLyricsItem(item, policy: policy, syncedOnly: syncedOnly)
                    }) else { break }
                    nextIndex += 1
                }
                while let outcome = await group.next() {
                    switch outcome {
                    case .applied(let kind):
                        if kind == .synced { syncedApplied += 1 } else { plainApplied += 1 }
                    case .retained: retainedCount += 1
                    case .instrumental: instrumentalCount += 1
                    case .ambiguous: ambiguousCount += 1
                    case .plainOnlySkipped: plainOnlySkippedCount += 1
                    case .notFound: notFoundCount += 1
                    case .failed(let message): failures.append(message)
                    case .cancelled:
                        stopped = true
                        group.cancelAll()
                        continue
                    }
                    completedCount += 1
                    await persistNow()
                    if Task.isCancelled || stopped {
                        stopped = true
                        group.cancelAll()
                    } else if nextIndex < items.count {
                        let item = items[nextIndex]
                        if group.addTaskUnlessCancelled(operation: {
                            await self.fetchLyricsItem(item, policy: policy, syncedOnly: syncedOnly)
                        }) { nextIndex += 1 }
                    }
                }
            }
            await persistNow()

            if isSingleManual {
                if !failures.isEmpty {
                    notice = failures.joined(separator: "\n")
                }
            } else {
                var lines: [String] = []
                lines.append(L10n.text("Synced lyrics added to drafts: \(syncedApplied)",
                                       "已填入同步歌词：\(syncedApplied)"))
                if plainApplied > 0 {
                    lines.append(L10n.text("Plain lyrics added to drafts: \(plainApplied)",
                                           "已填入纯文本歌词：\(plainApplied)"))
                }
                if retainedCount > 0 {
                    lines.append(L10n.text("Kept original lyrics (by rule): \(retainedCount)",
                                           "按规则保留原歌词：\(retainedCount)"))
                }
                if instrumentalCount > 0 {
                    lines.append(L10n.text("Instrumental (no lyrics): \(instrumentalCount)",
                                           "纯音乐（无歌词）：\(instrumentalCount)"))
                }
                if ambiguousCount > 0 {
                    lines.append(L10n.text("Multiple versions (choose manually): \(ambiguousCount)",
                                           "多个歌词版本待手选：\(ambiguousCount)"))
                }
                if plainOnlySkippedCount > 0 {
                    lines.append(L10n.text("Skipped (plain lyrics only): \(plainOnlySkippedCount)",
                                           "仅纯文本已跳过：\(plainOnlySkippedCount)"))
                }
                if notFoundCount > 0 {
                    lines.append(L10n.text("No lyrics found: \(notFoundCount)",
                                           "未找到歌词：\(notFoundCount)"))
                }
                if skippedExisting > 0 {
                    lines.append(L10n.text("Skipped (lyrics already present): \(skippedExisting)",
                                           "已跳过（已有歌词）：\(skippedExisting)"))
                }
                if skippedMissingMeta > 0 {
                    lines.append(L10n.text("Skipped (missing title or artist): \(skippedMissingMeta)",
                                           "已跳过（缺少歌名或艺术家）：\(skippedMissingMeta)"))
                }
                if !failures.isEmpty {
                    lines.append(L10n.text("Failed: \(failures.count)", "处理失败：\(failures.count)"))
                }
                if Task.isCancelled || stopped {
                    lines.append(L10n.text("Stopped. Unprocessed: \(items.count - completedCount)",
                                           "已停止，尚未处理：\(items.count - completedCount)"))
                }
                if syncedApplied > 0 || plainApplied > 0 {
                    lines.append(L10n.text("Review the drafts before saving to your files.",
                                           "请预览草稿，确认后保存到文件。"))
                }
                lines.append(contentsOf: failures.prefix(5))
                if let persistenceNotice = notice { lines.append(persistenceNotice) }
                notice = lines.joined(separator: "\n")
            }
        }
    }

    private enum LyricsFetchOutcome: Sendable {
        case applied(LyricsKind)
        case retained, instrumental, ambiguous, plainOnlySkipped, notFound, cancelled
        case failed(String)
    }

    private func fetchLyricsItem(_ item: AudioDocument, policy: MetadataApplicationPolicy,
                                 syncedOnly: Bool) async -> LyricsFetchOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let id = item.id.uuidString
        activeTaskItems.append(ActiveTaskItem(id: id, fileName: item.fileName, phase: .fetchingLyrics))
        activeTaskItems.sort { ($0.fileName, $0.id) < ($1.fileName, $1.id) }
        updateLyricsFetchProgress()
        defer {
            activeTaskItems.removeAll { $0.id == id }
            updateLyricsFetchProgress()
        }
        lyricsCandidates.removeValue(forKey: item.id)
        retainedLyricsOffers.removeValue(forKey: item.id)
        lyricsNotices.removeValue(forKey: item.id)

        let query = LRCLIBQuery(title: item.draft.title, artist: item.draft.artist,
                                album: item.draft.album, duration: item.duration)
        do {
            guard item.lyricsIndexed == true else {
                throw MusTagError.message(L10n.text(
                    "The original lyrics could not be verified. Reimport the file to fetch lyrics.",
                    "无法核验原歌词，请重新导入此文件后再获取歌词。"))
            }
            let result = try await lyricsService.lookup(query, syncedOnly: syncedOnly)
            try Task.checkCancellation()
            switch result {
            case .matched(let matchedLyrics, _):
                let existingRef = item.draftLyrics ?? item.originalLyrics
                let existingLyrics: AudioLyrics?
                if let existingRef {
                    existingLyrics = try await fileStore.readLyrics(existingRef)
                } else {
                    existingLyrics = nil
                }
                if policy.shouldApply(lyrics: matchedLyrics, over: existingLyrics) {
                    let stored = try await fileStore.storeLyrics(matchedLyrics)
                    try Task.checkCancellation()
                    if let index = documents.firstIndex(where: { $0.id == item.id }) {
                        documents[index].draftLyrics = stored
                    }
                    return .applied(matchedLyrics.kind)
                } else {
                    retainedLyricsOffers[item.id] = matchedLyrics
                    lyricsNotices[item.id] = L10n.text("Kept original lyrics under your match write rules.",
                                                       "已按匹配写入规则保留原歌词。")
                    return .retained
                }
            case .instrumental:
                lyricsNotices[item.id] = L10n.text("LRCLIB marked this track as instrumental (no lyrics).",
                                                   "LRCLIB 标记此曲为纯音乐（无歌词）。")
                return .instrumental
            case .plainOnlySkipped:
                lyricsNotices[item.id] = L10n.text("LRCLIB only had plain lyrics; skipped because Synced lyrics only is enabled.",
                                                   "LRCLIB 仅找到纯文本歌词，已按「仅获取同步歌词」设置跳过。")
                return .plainOnlySkipped
            case .ambiguous(let records):
                lyricsCandidates[item.id] = records
                lyricsNotices[item.id] = L10n.text("LRCLIB found multiple lyrics versions. Choose one in track details.",
                                                   "LRCLIB 找到多个歌词版本，请在单曲详情中选择。")
                return .ambiguous
            case .notFound:
                lyricsNotices[item.id] = L10n.text("No matching lyrics found on LRCLIB.",
                                                   "未在 LRCLIB 找到匹配歌词。")
                return .notFound
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            lyricsNotices[item.id] = error.localizedDescription
            return .failed(item.fileName + ": " + error.localizedDescription)
        }
    }

    private func updateLyricsFetchProgress() {
        currentFile = activeTaskItems.map(\.fileName).joined(separator: " · ")
        if activeTaskItems.count > 1 {
            operation = L10n.text("Fetching lyrics · \(activeTaskItems.count) files",
                                  "正在获取歌词 · \(activeTaskItems.count) 个文件")
        } else if let active = activeTaskItems.first {
            operation = active.phase.title
        }
    }

    func remove(_ ids: Set<UUID>) {
        guard !isWorking else { return }
        dismissMatchBatch()
        documents.removeAll { ids.contains($0.id) }
        ids.forEach {
            candidates.removeValue(forKey: $0)
            appliedCandidates.removeValue(forKey: $0)
            lyricsCandidates.removeValue(forKey: $0)
            retainedLyricsOffers.removeValue(forKey: $0)
            lyricsNotices.removeValue(forKey: $0)
        }
        schedulePersistence()
    }

    func removeFolder(_ folder: AudioFolder) {
        guard !isWorking else { return }
        let removedIDs = Set(documents.filter { $0.importFolderIDs == [folder.id] }.map(\.id))
        dismissMatchBatch()
        documents.removeAll { removedIDs.contains($0.id) }
        for index in documents.indices {
            documents[index].importFolderIDs?.remove(folder.id)
        }
        removedIDs.forEach {
            candidates.removeValue(forKey: $0)
            appliedCandidates.removeValue(forKey: $0)
            lyricsCandidates.removeValue(forKey: $0)
            retainedLyricsOffers.removeValue(forKey: $0)
            lyricsNotices.removeValue(forKey: $0)
        }
        folders.removeAll { $0.id == folder.id }
        schedulePersistence()
    }

    func importFiles(_ urls: [URL]) {
        // The document picker can return its selection during a foreground check.
        if isReconciling { enqueueLocalImports(urls); return }
        importFiles(PendingImport(urls: urls, batchID: nil))
    }

    private func importFiles(_ request: PendingImport) {
        let urls = request.urls
        guard !isWorking else { return }
        guard begin(.importing, total: 0) else {
            if let notice { request.completion?([notice], false) }
            finishLocalImportsIfQueueEmpty()
            drainLocalImports()
            return
        }
        activeImportBatchID = request.batchID
        isImportingLocalFiles = true
        let scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        runOperation { [self] in
            var importFailures: [String] = []
            defer {
                request.completion?(importFailures, Task.isCancelled)
                activeImportBatchID = nil
                scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
                finishLocalImportsIfQueueEmpty()
                finish()
            }
            do {
                let result = try await withFileProgress(.importing) { progress in
                    try await self.fileStore.importFiles(from: urls, progress: progress)
                }
                activeTaskItems = []
                let failures = result.failures
                let library = AudioLibrary(documents: documents, folders: folders)
                // Path normalization and draft/artwork comparisons can be expensive.
                // Finish merging even after cancellation: successfully read files must be kept.
                let merged = await Task.detached(priority: .userInitiated) {
                    LibraryImportMerge(result, into: library)
                }.value
                documents = merged.library.documents
                folders = merged.library.folders
                let refreshedIDs = merged.refreshedIDs
                candidates = candidates.filter { !refreshedIDs.contains($0.key) }
                appliedCandidates = appliedCandidates.filter { !refreshedIDs.contains($0.key) }
                lyricsCandidates = lyricsCandidates.filter { !refreshedIDs.contains($0.key) }
                retainedLyricsOffers = retainedLyricsOffers.filter { !refreshedIDs.contains($0.key) }
                lyricsNotices = lyricsNotices.filter { !refreshedIDs.contains($0.key) }
                await persistNow()
                importFailures = failures
                if persistedRevision != revision, let notice { importFailures.append(notice) }
                if !failures.isEmpty {
                    guard request.completion == nil else { return }
                    notice = L10n.text("Some files could not be imported:\n", "部分文件未能导入：\n") + failures.prefix(8).joined(separator: "\n")
                } else if result.documents.isEmpty && (result.folders.isEmpty || request.batchID != nil) {
                    let missing = L10n.text("No supported audio files found. Choose \(AudioFormats.english) files.", "没有找到支持的音频文件。请选择 \(AudioFormats.chinese) 文件。")
                    importFailures.append(missing)
                    if request.completion == nil { notice = missing }
                } else if merged.refreshedDrafts > 0 {
                    notice = L10n.text("Original files refreshed. Your edited fields were kept in the draft; review them against the current file before saving.", "已重新读取原文件。你编辑过的字段仍保留在草稿中，请对照当前文件重新预览后保存。")
                }
            } catch is CancellationError {
                if request.completion == nil { notice = L10n.text("Import cancelled.", "已取消导入。") }
            } catch {
                importFailures = [error.localizedDescription]
                if request.completion == nil { notice = error.localizedDescription }
            }
        }
    }

    func dismissMatchBatch() {
        guard let matchBatch, !matchBatch.isRunning else { return }
        self.matchBatch = nil
    }

    private func finishBatchReview(for id: UUID) {
        guard let batch = matchBatch, !batch.isRunning, batch.changedIDs.contains(id) else { return }
        batch.finishReview(of: id)
        if batch.changedIDs.isEmpty && batch.pending == 0 && batch.unprocessed == 0 {
            dismissMatchBatch()
        }
    }

    @discardableResult
    func retryFailedMatches() -> Bool {
        guard !isWorking, let batch = matchBatch, !batch.isRunning,
              let failed = batch.issues[.failed] else { return false }
        let items = documents.filter { failed.contains($0.id) }
        guard !items.isEmpty, items.count == 1 || pro.require(.batchEdit) else { return false }
        startIdentification(items, automaticallyApply: true, batch: batch, retry: true)
        return batch.isRunning
    }

    func identify(_ ids: Set<UUID>, automaticallyApply: Bool = false, respectScrapeScope: Bool = false,
                  folderID: String? = nil) {
        guard !isWorking else { return }
        let targets = documents.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        guard targets.count == 1 || pro.require(.batchEdit) else { return }
        let scope: ScrapeScope = respectScrapeScope ? scrapeScope : .all
        let items = targets.filter(scope.includes)
        let skipped = targets.count - items.count
        let skippedSummary = L10n.text("Skipped (complete tags): \(skipped)",
                                       "已跳过（标签已完整）：\(skipped)")
        guard !items.isEmpty else {
            dismissMatchBatch()
            completedCount = 0
            totalCount = 0
            notice = skippedSummary + "\n" + L10n.text(
                "No tracks are missing tags or cover art. To re-scrape all tracks, change the scraping scope in Settings or open a track's details.",
                "没有缺失标签或封面的歌曲。如需全部重新刮削，可在「设置」中调整刮削范围，或进入单曲详情页重新匹配。")
            return
        }
        let batch = automaticallyApply && respectScrapeScope
            ? MatchBatch(folderID: folderID, total: items.count, skipped: skipped) : nil
        startIdentification(items, automaticallyApply: automaticallyApply, batch: batch)
    }

    private func startIdentification(_ items: [AudioDocument], automaticallyApply: Bool,
                                     batch: MatchBatch?, retry: Bool = false) {
        guard recognitionProvider != .acoustID || hasAPIKey else {
            settingsNavigationPath = NavigationPath()
            selectedTab = .settings
            return
        }
        guard begin(.identifying, total: items.count) else { return }
        if let batch {
            if retry { batch.startRetry() }
            // Refresh row contents as each result arrives, but defer moving rows
            // between sections until this run has stopped or finished.
            frozenCompletedIDs = Set(documents.lazy.filter(\.isScrapedOrComplete).map(\.id))
            matchBatch = batch
        }
        let key = apiKey
        let provider = recognitionProvider
        let policy = metadataApplicationPolicy
        runOperation { [self] in
            defer { finish() }
            var failures: [String] = []
            let results = batch ?? MatchBatch(folderID: nil, total: items.count, skipped: 0)
            var stopped = false
            let concurrency = provider == .shazamKit ? Self.shazamRecognitionConcurrency : 1
            await withTaskGroup(of: (Int, RecognitionOutcome).self) { group in
                var nextIndex = 0
                let identify: @Sendable (Int) async -> (Int, RecognitionOutcome) = { index in
                    let outcome = await self.identifyItem(items[index], key: key, provider: provider,
                                                          policy: policy, automaticallyApply: automaticallyApply)
                    return (index, outcome)
                }
                for index in items.indices.prefix(concurrency) {
                    guard group.addTaskUnlessCancelled(operation: { await identify(index) }) else { break }
                    nextIndex += 1
                }
                while let (index, outcome) = await group.next() {
                    let item = items[index]
                    if case .cancelled = outcome {
                        stopped = true
                        group.cancelAll()
                        continue
                    }
                    record(outcome, for: item, in: results)
                    if batch == nil {
                        if case .failed(let message) = outcome { failures.append(message) }
                        // The editor can resolve or reclassify a pending batch item.
                        if let previous = matchBatch, previous.issue(for: item.id) != nil {
                            record(outcome, for: item, in: previous)
                        }
                    }
                    completedCount += 1
                    // Serialize snapshots as files finish, regardless of their input order.
                    await persistNow()
                    if Task.isCancelled || stopped {
                        stopped = true
                        group.cancelAll()
                    } else if nextIndex < items.count {
                        let index = nextIndex
                        if group.addTaskUnlessCancelled(operation: { await identify(index) }) { nextIndex += 1 }
                    }
                }
            }
            // begin() cancels pending debounced edits; persist even if the first file was cancelled.
            await persistNow()
            results.finish(stopped: Task.isCancelled || stopped)
            if batch != nil {
                frozenCompletedIDs = nil
                cachedGroups = nil
            } else if automaticallyApply {
                let applied = results.matched
                let pending = results.issues[.chooseVersion]?.count ?? 0
                let unmatched = results.issues[.noMatch]?.count ?? 0
                let detailWarnings = results.warnings
                var lines = [
                    L10n.text("Added to drafts: \(applied)", "已填入草稿：\(applied)"),
                    L10n.text("Needs manual selection: \(pending)", "待手动确认：\(pending)"),
                    L10n.text("No match: \(unmatched)", "未找到匹配：\(unmatched)"),
                    L10n.text("Failed: \(failures.count)", "处理失败：\(failures.count)")
                ]
                if detailWarnings > 0 {
                    lines.append(L10n.text("Metadata or cover notices: \(detailWarnings)", "补全或封面提示：\(detailWarnings)"))
                }
                if Task.isCancelled || stopped {
                    lines.append(L10n.text("Stopped. Unprocessed: \(items.count - completedCount)",
                                           "已停止，尚未处理：\(items.count - completedCount)"))
                }
                lines.append(L10n.text("Review the drafts before saving to your files.", "请预览草稿，确认后保存到文件。"))
                lines.append(contentsOf: failures.prefix(5))
                if let persistenceNotice = notice { lines.append(persistenceNotice) }
                notice = lines.joined(separator: "\n")
            } else if !failures.isEmpty {
                notice = failures.prefix(5).joined(separator: "\n")
            }
        }
    }

    private enum RecognitionOutcome: Sendable {
        case applied(hasWarning: Bool)
        case pending, unmatched, identified, cancelled
        case failed(String)
    }

    private func record(_ outcome: RecognitionOutcome, for item: AudioDocument, in batch: MatchBatch) {
        switch outcome {
        case .applied(let hasWarning):
            if let after = document(item.id) {
                batch.recordMatch(before: item, after: after, hasWarning: hasWarning)
            }
        case .pending: batch.record(.chooseVersion, id: item.id)
        case .unmatched: batch.record(.noMatch, id: item.id)
        case .failed: batch.record(.failed, id: item.id)
        case .identified, .cancelled: break
        }
    }

    /// Each worker owns one file; UI and draft mutations stay isolated to MainActor.
    private func identifyItem(_ item: AudioDocument, key: String, provider: RecognitionProvider,
                              policy: MetadataApplicationPolicy, automaticallyApply: Bool) async -> RecognitionOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let id = item.id.uuidString
        activeTaskItems.append(ActiveTaskItem(id: id, fileName: item.fileName, phase: .identifying))
        activeTaskItems.sort { ($0.fileName, $0.id) < ($1.fileName, $1.id) }
        updateRecognitionProgress()
        defer {
            activeTaskItems.removeAll { $0.id == id }
            updateRecognitionProgress()
        }
        candidates.removeValue(forKey: item.id)
        appliedCandidates.removeValue(forKey: item.id)
        lyricsCandidates.removeValue(forKey: item.id)
        retainedLyricsOffers.removeValue(forKey: item.id)
        lyricsNotices.removeValue(forKey: item.id)
        do {
            let url = try await fileStore.recognitionURL(item)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let matches = try await recognition.identify(url: url, apiKey: key, provider: provider,
                                                         lookUpAppleMusic: policy.lookUpAppleMusic)
            try Task.checkCancellation()
            candidates[item.id] = matches
            guard automaticallyApply else {
                setScrapeStatus(matches.isEmpty ? .failed : .pending, for: item.id)
                setError(matches.isEmpty ? L10n.text("No match found. Try another recognition provider or edit manually.",
                                                    "未找到匹配，可切换识别服务或手动编辑。") : nil, for: item.id)
                return .identified
            }
            switch MusicRecognitionService.automaticMatch(from: matches) {
            case .selected(let candidate):
                let warning = try await applyCandidate(candidate, to: item, policy: policy)
                return .applied(hasWarning: warning != nil)
            case .belowThreshold:
                setScrapeStatus(.pending, for: item.id)
                setError(L10n.text("Best similarity is below 90%. Choose a match manually; your draft was kept.",
                                   "最高相似度低于 90%，请手动选择匹配；已有草稿保持不变。"), for: item.id)
                return .pending
            case .ambiguous:
                setScrapeStatus(.pending, for: item.id)
                setError(provider == .shazamKit
                    ? L10n.text("Shazam returned several matches. Choose one manually; your draft was kept.",
                                "Shazam 返回了多个匹配，请手动选择；已有草稿保持不变。")
                    : L10n.text("Several matches share the highest similarity. Choose a song manually; your draft was kept.",
                                "存在多个最高相似度匹配，请手动选择；已有草稿保持不变。"), for: item.id)
                return .pending
            case .noMatch:
                setScrapeStatus(.failed, for: item.id)
                setError(L10n.text("No match found. Try another recognition provider or edit manually.",
                                   "未找到匹配，可切换识别服务或手动编辑。"), for: item.id)
                return .unmatched
            }
        } catch is CancellationError { return .cancelled }
        catch {
            guard !Task.isCancelled else { return .cancelled }
            setScrapeStatus(.failed, for: item.id)
            setError(error.localizedDescription, for: item.id)
            return .failed(item.fileName + ": " + error.localizedDescription)
        }
    }

    private func setScrapeStatus(_ status: ScrapeStatus, for id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].draftScrapeStatus = status
    }

    private func setRecognitionPhase(_ phase: ActiveTaskPhase, for id: UUID) {
        guard let index = activeTaskItems.firstIndex(where: { $0.id == id.uuidString }) else { return }
        activeTaskItems[index].phase = phase
        if taskPhase != .identifying { taskPhase = phase }
        updateRecognitionProgress()
    }

    private func updateRecognitionProgress() {
        currentFile = activeTaskItems.map(\.fileName).joined(separator: " · ")
        if activeTaskItems.count > 1 {
            operation = L10n.text("Identifying · \(activeTaskItems.count) files",
                                  "正在识别 · \(activeTaskItems.count) 个文件")
        } else if let active = activeTaskItems.first {
            operation = active.phase.title
        }
    }

    func plannedFilenames(_ inputs: [FilenameRenameInput], policy: SaveFilenamePolicy) async throws -> [UUID: PlannedFilename] {
        guard pro.isPro else { return [:] }
        return try await fileStore.plannedFilenames(inputs, policy: policy)
    }

    /// Called only after the review sheet's explicit confirmation.
    @discardableResult
    func save(_ ids: Set<UUID>, policy: SaveFilenamePolicy? = nil, keepNames: Set<UUID> = [],
              confirmedNames: [UUID: PlannedFilename]? = nil) -> Bool {
        let policy = policy ?? saveFilenamePolicy
        guard !isWorking else { return false }
        let items = documents.filter { ids.contains($0.id) && $0.hasChanges }
        guard !items.isEmpty, items.count == 1 || pro.require(.batchSave),
              policy == .keepOriginal || pro.require(.rename),
              begin(.saving, total: items.count) else { return false }
        runOperation { [self] in
            defer { finish() }
            var failures: [String] = []
            var savedIDs: [UUID] = []
            var stopped = false
            for item in items {
                if Task.isCancelled {
                    stopped = true
                    break
                }
                currentFile = item.fileName
                activeTaskItems = [ActiveTaskItem(id: item.id.uuidString, fileName: currentFile, phase: .saving)]
                do {
                    let keep = keepNames.contains(item.id) || (confirmedNames != nil && confirmedNames?[item.id] == nil)
                    let (saved, _) = try await fileStore.save(item, policy: keep ? .keepOriginal : policy,
                                                              confirmedName: confirmedNames?[item.id])
                    localFilesRevision += 1
                    if let warning = saved.error { failures.append(item.fileName + ": " + warning) }
                    if let index = documents.firstIndex(where: { $0.id == item.id }) { documents[index] = saved }
                    finishBatchReview(for: saved.id)
                    lyricsCandidates.removeValue(forKey: saved.id)
                    retainedLyricsOffers.removeValue(forKey: saved.id)
                    lyricsNotices.removeValue(forKey: saved.id)
                    if AudioExportEligibility.canExport(saved) {
                        savedIDs.append(saved.id)
                    }
                } catch is CancellationError {
                    stopped = true
                    break
                } catch {
                    setError(error.localizedDescription, for: item.id)
                    failures.append(item.fileName + ": " + error.localizedDescription)
                }
                completedCount += 1
                await persistNow()
            }
            await refreshBackups()
            if !savedIDs.isEmpty {
                saveSummary = SaveSummary(savedIDs: savedIDs, totalCount: items.count, failures: failures, cancelled: stopped)
            }
            if !failures.isEmpty { notice = failures.prefix(5).joined(separator: "\n") }
        }
        return true
    }

    func dismissSaveSummary() {
        saveSummary = nil
    }

    private func pruneSaveSummary() {
        guard var summary = saveSummary else { return }
        let validIDs = AudioExportEligibility.exportableDocuments(forOrderedIDs: summary.savedIDs, in: documents).map(\.id)
        if validIDs.isEmpty {
            saveSummary = nil
        } else if validIDs != summary.savedIDs {
            summary.savedIDs = validIDs
            saveSummary = summary
        }
    }

    func openSavedDocumentInOtherApp() {
        let saved = exportableSavedDocuments
        guard saved.count == 1 else { return }
        requestOpenInOtherApp(documentID: saved[0].id, fromSaveSummary: true)
    }

    func shareSavedDocuments() {
        let saved = exportableSavedDocuments
        guard !saved.isEmpty else { return }
        requestShare(documentIDs: saved.map(\.id), fromSaveSummary: true)
    }

    func requestOpenInOtherApp(documentID: UUID, fromSaveSummary: Bool = false) {
        guard canExportLocalFiles, let doc = document(documentID), AudioExportEligibility.canExport(doc) else { return }
        prepareDocumentExport([doc], kind: .openInOtherApp, fromSaveSummary: fromSaveSummary)
    }

    func requestShare(documentIDs: [UUID], collectionTitle: String? = nil, fromSaveSummary: Bool = false) {
        guard canExportLocalFiles, !documentIDs.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var targets: [AudioDocument] = []
        targets.reserveCapacity(documentIDs.count)
        for id in documentIDs where seen.insert(id).inserted {
            guard let doc = byID[id], AudioExportEligibility.canExport(doc) else { return }
            targets.append(doc)
        }
        guard !targets.isEmpty else { return }
        prepareDocumentExport(targets, kind: .share, collectionTitle: collectionTitle, fromSaveSummary: fromSaveSummary)
    }

    func hasUnsavedDraft(at localURL: URL, isDirectory: Bool) -> Bool {
        if cachedUnsavedPaths == nil {
            var files = Set<String>(), directories = Set<String>()
            for doc in documents where doc.hasChanges {
                let path = doc.url.standardizedFileURL.path
                files.insert(path)
                var parent = (path as NSString).deletingLastPathComponent
                while !parent.isEmpty && directories.insert(parent).inserted {
                    parent = (parent as NSString).deletingLastPathComponent
                }
            }
            cachedUnsavedPaths = (files, directories)
        }
        guard let paths = cachedUnsavedPaths else { return false }
        let candidates = isDirectory ? paths.directories : paths.files
        return !candidates.isEmpty && candidates.contains(localURL.standardizedFileURL.path)
    }

    func requestOpenInOtherApp(localURL: URL) {
        guard canExportLocalFiles, !hasUnsavedDraft(at: localURL, isDirectory: false) else { return }
        prepareLocalExport([localURL], kind: .openInOtherApp, expandDirectories: false)
    }

    func requestShare(localURLs: [URL], collectionTitle: String? = nil) {
        guard canExportLocalFiles, !localURLs.isEmpty else { return }
        prepareLocalExport(localURLs, kind: .share, expandDirectories: true, collectionTitle: collectionTitle)
    }

    func completeExport(requestID: UUID, completed: Bool) {
        guard let current = activeExportRequest, current.id == requestID else { return }
        activeExportRequest = nil
        if completed && current.dismissesSaveSummaryOnComplete {
            dismissSaveSummary()
        }
    }

    func handleOpenInUnavailable(for request: AudioExportRequest) {
        if activeExportRequest?.id == request.id {
            activeExportRequest = nil
        }
        guard let item = request.primaryItem else { return }
        exportFallback = AudioExportFallback(item: item, dismissesSaveSummaryOnComplete: request.dismissesSaveSummaryOnComplete)
    }

    func dismissExportFallback() {
        exportFallback = nil
    }

    func fallbackToShare(_ fallback: AudioExportFallback) {
        exportFallback = nil
        activeExportRequest = AudioExportRequest(
            kind: .share,
            items: [fallback.item],
            dismissesSaveSummaryOnComplete: fallback.dismissesSaveSummaryOnComplete
        )
    }

    private func prepareDocumentExport(_ targets: [AudioDocument],
                                       kind: AudioExportKind,
                                       collectionTitle: String? = nil,
                                       fromSaveSummary: Bool) {
        guard targets.count == 1 || pro.require(.batchShare) else { return }
        exportPreparationTask?.cancel()
        exportFallback = nil
        let exportRevision = revision
        exportPreparationTask = Task { [self] in
            let verification = await fileStore.verifiedExportFiles(for: targets)
            guard !Task.isCancelled, revision == exportRevision, canExportLocalFiles else { return }
            if !verification.missing.isEmpty {
                checkForExternalRemovals()
                let missingList = verification.missing.prefix(5).joined(separator: "\n")
                notice = L10n.text(
                    "Some local files changed or are no longer available:\n",
                    "以下本地文件已更改、不存在或无法访问：\n"
                ) + missingList
                return
            }
            let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
            var items: [AudioExportItem] = []
            items.reserveCapacity(verification.files.count)
            for verified in verification.files {
                guard let id = verified.documentID,
                      let current = byID[id],
                      AudioExportEligibility.canExport(current) else {
                    return
                }
                items.append(AudioExportItem(document: current, url: verified.url, fileSize: verified.fileSize, copies: verification.copies))
            }
            guard !items.isEmpty, items.count == 1 || pro.require(.batchShare) else { return }
            activeExportRequest = AudioExportRequest(
                kind: kind,
                items: items,
                collectionTitle: collectionTitle,
                dismissesSaveSummaryOnComplete: fromSaveSummary
            )
        }
    }

    private func prepareLocalExport(_ urls: [URL],
                                    kind: AudioExportKind,
                                    expandDirectories: Bool,
                                    collectionTitle: String? = nil) {
        exportPreparationTask?.cancel()
        exportFallback = nil
        let exportRevision = revision
        exportPreparationTask = Task { [self] in
            let verification = await fileStore.verifiedExportFiles(for: urls, expandDirectories: expandDirectories)
            guard !Task.isCancelled, revision == exportRevision, canExportLocalFiles else { return }
            if !verification.missing.isEmpty {
                checkForExternalRemovals()
                let missingList = verification.missing.prefix(5).joined(separator: "\n")
                notice = L10n.text(
                    "Some local files changed or are no longer available:\n",
                    "以下本地文件已更改、不存在或无法访问：\n"
                ) + missingList
                return
            }
            guard !verification.files.isEmpty else {
                notice = L10n.text("No files to share in the selected folder.", "所选文件夹中没有可分享的文件。")
                return
            }
            // A single selected directory may expand to multiple files.
            guard verification.files.count == 1 || pro.require(.batchShare) else { return }
            let unsavedPaths = Set(documents.filter(\.hasChanges).map { $0.url.standardizedFileURL.path })
            if verification.files.contains(where: { unsavedPaths.contains($0.url.standardizedFileURL.path) }) {
                return
            }
            let savedByPath = Dictionary(
                documents.filter(AudioExportEligibility.canExport).map { ($0.url.standardizedFileURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let indexed = verification.files.compactMap { savedByPath[$0.url.standardizedFileURL.path] }
            let checked = await fileStore.verifiedExportFiles(for: indexed)
            guard !Task.isCancelled, revision == exportRevision, canExportLocalFiles else { return }
            guard checked.missing.isEmpty else {
                notice = L10n.text("Local files changed or are unavailable. Refresh before sharing.",
                                   "本地文件已更改或无法访问，请刷新后再分享。")
                return
            }
            let copiesByID = Dictionary(uniqueKeysWithValues: checked.files.compactMap { file in
                file.documentID.map { ($0, file) }
            })
            let items = verification.files.compactMap { verified -> AudioExportItem? in
                if let doc = savedByPath[verified.url.standardizedFileURL.path] {
                    guard let copy = copiesByID[doc.id] else { return nil }
                    return AudioExportItem(document: doc, url: copy.url, fileSize: copy.fileSize, copies: checked.copies)
                }
                return AudioExportItem(localURL: verified.url, fileSize: verified.fileSize)
            }
            guard items.count == verification.files.count, items.count == 1 || pro.require(.batchShare) else { return }
            activeExportRequest = AudioExportRequest(kind: kind, items: items, collectionTitle: collectionTitle)
        }
    }

    @discardableResult
    func restore(_ backup: BackupRecord) -> Bool {
        guard !isWorking, pro.require(.restore), begin(.restoring, total: 1) else { return false }
        currentFile = backup.originalURL.lastPathComponent
        activeTaskItems = [ActiveTaskItem(id: backup.id.uuidString, fileName: currentFile, phase: .restoring)]
        runOperation { [self] in
            defer { finish() }
            do {
                var restored = try await fileStore.restore(backup)
                if let index = documents.firstIndex(where: { $0.id == restored.id || $0.url == restored.url }) {
                    restored.importFolderIDs = documents[index].importFolderIDs
                    documents[index] = restored
                } else {
                    // A just-removed folder may still be in the debounced on-disk index.
                    restored.importFolderIDs = restored.importFolderIDs?.intersection(folders.map(\.id))
                    documents.append(restored)
                }
                localFilesRevision += 1
                if let warning = restored.error { notice = warning }
                finishBatchReview(for: restored.id)
                appliedCandidates.removeValue(forKey: restored.id)
                candidates.removeValue(forKey: restored.id)
                lyricsCandidates.removeValue(forKey: restored.id)
                retainedLyricsOffers.removeValue(forKey: restored.id)
                lyricsNotices.removeValue(forKey: restored.id)
                completedCount = 1
                await persistNow()
                await refreshBackups()
            } catch { notice = error.localizedDescription }
        }
        return true
    }

    func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !Self.isUITesting { try APIKeyStore.save(trimmed) }
        apiKey = trimmed
    }

    func cancelOperation() { operationTask?.cancel() }

    private func indexBackupHistory() {
        historyTask?.cancel()
        let records = backupRecords
        let library = documents
        historyTask = Task { [weak self, historyIndex] in
            do {
                let basic = try await historyIndex.basic(records: records, documents: library)
                try Task.checkCancellation()
                self?.backupHistory = basic
                if let enriched = try await historyIndex.enriched(basic) {
                    try Task.checkCancellation()
                    self?.backupHistory = enriched
                }
            } catch is CancellationError { } catch { self?.notice = error.localizedDescription }
        }
    }

    func previewRestore(_ backup: BackupRecord) async throws -> RestorePreview {
        let lease = try LocalLibraryAccess.shared.acquire(localLibraryDirectory)
        defer { lease.release() }
        return try await fileStore.previewRestore(backup)
    }

    func storageUsage() async -> StorageUsage { await fileStore.storageUsage() }

    func recentlyDeletedBytes() async -> Int64? { await fileStore.recentlyDeletedBytes() }

    func cleanBackupHistory(clearAll: Bool) async {
        guard canDeleteLocalFiles else {
            notice = L10n.text("History cleanup could not start. Try again after the current file operation finishes.",
                               "撤销历史清理未执行。请在当前文件操作结束后重试。")
            return
        }
        let lease: LocalLibraryAccess.Lease
        do { lease = try LocalLibraryAccess.shared.acquire(localLibraryDirectory, deleting: true) }
        catch { notice = error.localizedDescription; return }
        dismissSaveSummary()
        isCleaningHistory = true
        defer {
            lease.release()
            isCleaningHistory = false
            if revision != persistedRevision || needsArtworkCollection { schedulePersistence() }
            drainLocalImports()
            startPendingExternalCheck()
        }
        do { try await fileStore.cleanBackupHistory(clearAll: clearAll) }
        catch { notice = error.localizedDescription }
        await refreshBackups()
    }

    func refreshBackups() async {
        let request = UUID()
        backupRefreshID = request
        do {
            // Start the in-memory index as soon as the journal is decoded. Checking the
            // availability of thousands of distinct local paths can finish independently.
            let records = try await fileStore.backups()
            guard backupRefreshID == request else { return }
            backupRecords = records
            await refreshMissingBackupAudio()
        } catch {
            if backupRefreshID == request { notice = error.localizedDescription }
        }
    }

    func refreshMissingBackupAudio() async {
        let request = backupRefreshID
        let missing = await fileStore.missingBackupAudio(in: backupRecords)
        guard request == backupRefreshID, !Task.isCancelled else { return }
        missingBackupAudioIDs = missing
    }

    // File enumeration and deletion stay synchronous on the store actor. Coalesce
    // bursts of filenames instead of queuing one main-actor task per disk entry.
    private func withFileProgress<T>(_ phase: ActiveTaskPhase, requestID: UUID? = nil,
                                     work: (@escaping AudioFileStore.ProgressHandler) async throws -> T) async rethrows -> T {
        let (stream, writer) = AsyncStream<AudioFileStore.FileProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let updates = Task {
            for await update in stream {
                guard !Task.isCancelled, taskPhase == phase,
                      requestID == nil || deletionRequestID == requestID else { break }
                activeTaskItems = [ActiveTaskItem(id: update.url.path, fileName: update.url.lastPathComponent, phase: phase)]
                if phase == .deleting { completedCount = update.completed }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        defer { writer.finish(); updates.cancel() }
        return try await work { writer.yield($0) }
    }

    private func begin(_ phase: ActiveTaskPhase, total: Int) -> Bool {
        guard canPersist else { return false }
        do { activityLease = try LocalLibraryAccess.shared.acquire(localLibraryDirectory) }
        catch { notice = error.localizedDescription; return false }
        persistenceTask?.cancel()
        exportPreparationTask?.cancel()
        exportPreparationTask = nil
        dismissSaveSummary()
        notice = nil
        taskPhase = phase
        operation = phase == .importing ? L10n.text("Importing", "正在导入") : phase.title
        currentFile = ""
        completedCount = 0
        totalCount = total
        return true
    }

    private func runOperation(_ body: @escaping @MainActor () async -> Void) {
        // An earlier idle save may still be collecting unused covers. Let it
        // finish before this operation stages any as-yet unpublished references.
        let precedingWrite = activeWrite
        operationTask = Task {
            await precedingWrite?.value
            await body()
        }
    }

    private func finish() {
        activeTaskItems = []
        taskPhase = nil
        operation = nil
        currentFile = ""
        operationTask = nil
        activityLease?.release()
        activityLease = nil
        if needsArtworkCollection { schedulePersistence() }
        drainLocalImports()
        startPendingExternalCheck()
    }

    private func setError(_ message: String?, for id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].error = message
    }

    private func schedulePersistence() {
        persistenceTask?.cancel()
        persistenceTask = Task {
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            await persistNow()
        }
    }

    func persistNow() async {
        // Scene transitions can arrive while the initial actor read is still pending.
        // Never replace an unread or unreadable on-disk index with an empty model.
        // Recheck after earlier scene/debounce writes finish. A delayed older
        // snapshot must never replace a newer draft or race a deletion.
        while let activeWrite { await activeWrite.value }
        guard canPersist, deletionLease == nil, !isDeletingLocalFiles, !isReconciling, !isCleaningHistory else { return }
        let currentRevision = revision
        let collect = operation == nil
        guard currentRevision != persistedRevision || (collect && needsArtworkCollection) else { return }
        let snapshot = AudioLibrary(documents: documents, folders: folders)
        let lease: LocalLibraryAccess.Lease
        do { lease = try LocalLibraryAccess.shared.acquire(localLibraryDirectory) }
        catch { notice = error.localizedDescription; return }
        let task = Task {
            defer {
                lease.release()
                activeWrite = nil
            }
            do {
                if currentRevision != persistedRevision {
                    try await fileStore.persistLibrary(snapshot, collectArtwork: collect)
                    persistedRevision = currentRevision
                } else {
                    await fileStore.collectUnusedArtworkFromDisk()
                }
                needsArtworkCollection = !collect
            } catch { notice = error.localizedDescription }
        }
        activeWrite = task
        await task.value
    }

    #if DEBUG
    /// A genuine encoded audio file, isolated from user files, for end-to-end UI tests.
    private static func makeUITestAudio(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("UI Test.m4a")
        var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000
        ])
        guard let format = file?.processingFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100),
              let samples = buffer.floatChannelData?[0] else {
            throw MusTagError.message("Could not create UI test audio.")
        }
        buffer.frameLength = 44_100
        for frame in 0..<44_100 {
            samples[frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44_100) * 0.2)
        }
        try file?.write(from: buffer)
        file = nil
        try NativeMetadataCodec().write(AudioTags(title: "Original title", artist: "Test artist", album: "Test album"), to: url)
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-with-complete-tags") {
            try CoverArtUITestSupport.writeCompleteMetadata(to: url, title: "Original title")
        }
        return url
    }
    #endif
}

enum TagField: String, CaseIterable, Identifiable {
    case title, artist, album, albumArtist, year, trackNumber, discNumber, genre
    var id: String { rawValue }
    var label: String {
        switch self {
        case .title: return L10n.text("Title", "歌名")
        case .artist: return L10n.text("Artist", "艺术家")
        case .album: return L10n.text("Album", "专辑")
        case .albumArtist: return L10n.text("Album artist", "专辑艺术家")
        case .year: return L10n.text("Release date", "发行日期")
        case .trackNumber: return L10n.text("Track", "曲序")
        case .discNumber: return L10n.text("Disc", "碟号")
        case .genre: return L10n.text("Genre", "流派")
        }
    }
    var keyPath: WritableKeyPath<AudioTags, String> {
        switch self {
        case .title: return \.title
        case .artist: return \.artist
        case .album: return \.album
        case .albumArtist: return \.albumArtist
        case .year: return \.year
        case .trackNumber: return \.trackNumber
        case .discNumber: return \.discNumber
        case .genre: return \.genre
        }
    }
    func value(in tags: AudioTags) -> String { tags[keyPath: keyPath] }
    func set(_ value: String, in tags: inout AudioTags) { tags[keyPath: keyPath] = value }
}
