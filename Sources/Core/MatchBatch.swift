import Foundation
import Observation

/// One library operation. These results are deliberately separate from a track's
/// persisted scrape status and from changes that were already in the library.
@MainActor
@Observable
final class MatchBatch {
    enum Issue: CaseIterable {
        case chooseVersion, noMatch, failed
    }

    struct Highlight: Identifiable {
        let id: UUID
        let title: String
        let artist: String
        let artwork: ArtworkReference?
        let addedCover: Bool
        let addedLyrics: Bool
        let changedTags: Bool
    }

    let folderID: String?
    let total: Int
    let skipped: Int
    private(set) var runID = UUID()
    private(set) var isRunning = true
    private(set) var isRetrying = false
    private(set) var stopped = false
    private(set) var matched = 0
    private(set) var addedCovers = 0
    private(set) var addedLyrics = 0
    private(set) var unchanged = 0
    private(set) var warnings = 0
    private(set) var recent: [Highlight] = []
    private(set) var covers: [ArtworkReference] = []
    private(set) var changedIDs: Set<UUID> = []
    private(set) var issues: [Issue: Set<UUID>] = [:]

    init(folderID: String?, total: Int, skipped: Int) {
        self.folderID = folderID
        self.total = total
        self.skipped = skipped
    }

    var pending: Int { issues.values.reduce(0) { $0 + $1.count } }
    var processed: Int { matched + pending }
    var unprocessed: Int { total - processed }

    func issue(for id: UUID) -> Issue? {
        Issue.allCases.first { issues[$0]?.contains(id) == true }
    }

    func startRetry() {
        runID = UUID()
        isRunning = true
        isRetrying = true
        stopped = false
        // Keep each failure until it has a new outcome, including when stopped.
    }

    func finish(stopped: Bool) {
        self.stopped = stopped
        isRunning = false
    }

    func finishReview(of id: UUID) {
        changedIDs.remove(id)
    }

    func record(_ issue: Issue, id: UUID) {
        if let previous = self.issue(for: id) { issues[previous]?.remove(id) }
        issues[issue, default: []].insert(id)
    }

    func recordMatch(before: AudioDocument, after: AudioDocument, hasWarning: Bool) {
        if let previous = issue(for: after.id) { issues[previous]?.remove(after.id) }
        matched += 1
        if hasWarning { warnings += 1 }
        let newCover = before.isMissingArtwork && !after.isMissingArtwork
        let newLyrics = before.draftLyrics == nil && after.draftLyrics != nil
        if newCover { addedCovers += 1 }
        if newLyrics { addedLyrics += 1 }
        let tagsChanged = before.draft != after.draft
        let changed = tagsChanged || before.draftArtwork != after.draftArtwork || before.draftLyrics != after.draftLyrics
        if after.hasChanges && changed {
            changedIDs.insert(after.id)
        } else {
            unchanged += 1
        }

        if let artwork = after.draftArtwork, artwork.byteCount > 0 {
            covers.removeAll { $0 == artwork }
            covers.insert(artwork, at: 0)
            if covers.count > 3 { covers.removeLast() }
        }
        let title = after.draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        recent.insert(Highlight(id: after.id, title: title.isEmpty ? after.fileName : title,
                                artist: after.draft.artist, artwork: after.draftArtwork,
                                addedCover: newCover, addedLyrics: newLyrics, changedTags: tagsChanged), at: 0)
        if recent.count > 3 { recent.removeLast() }
    }
}
