import AdaptyUI
import Combine
import MusicKit
import Network
import UIKit

/// Only the onboarding flow receives this handler. Page navigation waits for its response.
@MainActor
final class OnboardingPermissions: ObservableObject, AdaptySystemRequestsHandler {
    enum Phase { case idle, requesting, granted }
    @Published private(set) var phase: Phase = .idle

    private let musicStatus: () -> MusicAuthorization.Status
    private let requestMusic: () async -> MusicAuthorization.Status
    private let checkNetwork: () async -> Bool

    init(musicStatus: @escaping () -> MusicAuthorization.Status = { MusicAuthorization.currentStatus },
         requestMusic: @escaping () async -> MusicAuthorization.Status = { await MusicAuthorization.request() },
         checkNetwork: @escaping () async -> Bool = { await LocalNetworkCheck.run() }) {
        self.musicStatus = musicStatus
        self.requestMusic = requestMusic
        self.checkNetwork = checkNetwork
    }

    func handlePermission(_ permission: AdaptyPermission,
                          withCustomArgs customArgs: [String: String]?) async -> AdaptyPermissionResult {
        guard phase == .idle, !Task.isCancelled else { return .denied(nil) }
        phase = .requesting
        defer { phase = .idle }

        switch permission {
        case .music:
            var status = musicStatus()
            if status == .notDetermined { status = await requestMusic() }
            guard status == .authorized else { return .denied(status == .restricted ? "restricted" : "denied") }
        case .localNetwork:
            guard await checkNetwork() else { return .denied(nil) }
        default:
            return .denied("unsupported")
        }

        // The system sheet may still cover the button when the API returns.
        while UIApplication.shared.applicationState != .active, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled else { return .denied(nil) }
        phase = .granted
        try? await Task.sleep(for: .milliseconds(950))
        return .granted("granted")
    }

    func handleAppReviewRequest() async {}
}

private enum LocalNetworkCheck {
    /// iOS has no local-network authorization API. Browse for a short-lived, anonymous
    /// service of our own so success does not depend on a nearby NAS. A browser reaching
    /// .ready alone is not proof of access. Never accept connections or send any files.
    @MainActor
    static func run() async -> Bool {
        guard let listener = try? NWListener(using: .tcp) else { return false }
        let type = "_mustag-check._tcp"
        let name = UUID().uuidString
        listener.service = NWListener.Service(name: name, type: type)
        listener.newConnectionHandler = { $0.cancel() }
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
        let (results, continuation) = AsyncStream<Bool>.makeStream()
        browser.browseResultsChangedHandler = { results, _ in
            if results.contains(where: { result in
                guard case let .service(found, _, _, _) = result.endpoint else { return false }
                return found == name
            }) {
                continuation.yield(true)
            }
        }
        browser.stateUpdateHandler = { if case .failed = $0 { continuation.finish() } }
        listener.stateUpdateHandler = { if case .failed = $0 { continuation.finish() } }
        // Allow time to read the system prompt. A refusal, timeout or interruption
        // lets the user continue, without claiming that access was granted.
        let timeout = Task {
            var ticks = 0
            while ticks < 30 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                if UIApplication.shared.applicationState == .active { ticks += 1 }
            }
            continuation.finish()
        }
        defer {
            timeout.cancel()
            browser.cancel()
            listener.cancel()
            continuation.finish()
        }
        browser.start(queue: .main)
        listener.start(queue: .main)
        for await found in results { return found }
        return false
    }
}
