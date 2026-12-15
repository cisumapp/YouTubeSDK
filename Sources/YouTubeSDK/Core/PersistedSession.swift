import Foundation

/// The InnerTube session values that only the YouTube homepage hands out, kept between launches.
///
/// A cold launch used to download the homepage (600 KB+) before any request, once for
/// `visitorData` and again for the signature timestamp. On a weak connection that took the full
/// 60 s timeout and every search, browse and play waited on it.
enum PersistedSession {
    private static var defaults: UserDefaults { .standard }
    private static let prefix = "YouTubeSDK.session."
    /// ponytail: a week, a guess. YouTube's own VISITOR_INFO1_LIVE cookie lasts months.
    private static let visitorDataLifetime: TimeInterval = 7 * 86400

    static var visitorData: String? {
        get {
            guard let savedAt = defaults.object(forKey: prefix + "visitorDataSavedAt") as? Date,
                  Date().timeIntervalSince(savedAt) < visitorDataLifetime
            else { return nil }
            return defaults.string(forKey: prefix + "visitorData")
        }
        set {
            defaults.set(newValue, forKey: prefix + "visitorData")
            defaults.set(newValue == nil ? nil : Date(), forKey: prefix + "visitorDataSavedAt")
        }
    }

    /// VISIONOS's own visitor ID. Without it the first player request of a launch is answered
    /// LOGIN_REQUIRED and has to be sent again with the ID that answer carries: one more full round
    /// trip in front of the first song.
    static var visionOSVisitorData: String? {
        get { defaults.string(forKey: prefix + "visionOSVisitorData") }
        set { defaults.set(newValue, forKey: prefix + "visionOSVisitorData") }
    }

    static var signatureTimestamp: Int? {
        get { defaults.object(forKey: prefix + "sts") as? Int }
        set { defaults.set(newValue, forKey: prefix + "sts") }
    }

    static var signatureTimestampFetchedAt: Date? {
        get { defaults.object(forKey: prefix + "stsFetchedAt") as? Date }
        set { defaults.set(newValue, forKey: prefix + "stsFetchedAt") }
    }

    static var playerID: String? {
        get { defaults.string(forKey: prefix + "playerID") }
        set { defaults.set(newValue, forKey: prefix + "playerID") }
    }
}

extension InnerTubeAPI {
    /// Waits for `task` up to `limit`; `nil` if it has not finished by then. The task keeps
    /// running either way.
    static func wait<T: Sendable>(for task: Task<T, Never>, upTo limit: Duration) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = ResumeOnce(continuation)
            Task { once.resume(await task.value) }
            Task {
                try? await Task.sleep(for: limit)
                once.resume(nil)
            }
        }
    }
}

extension InnerTubeAPI {
    /// Runs `operation`, and if it has not answered after `delay`, runs it a second time alongside
    /// and takes whichever answers first.
    ///
    /// On a lossy link a request's time is decided by its connection, not its size: a 15 KB player
    /// answer took 20-29 s on Network Link Conditioner's Very Bad Network (10% loss, 500 ms), because
    /// a lost handshake or data packet backs TCP off 1, 2, 4, 8 s while a fresh connection would be
    /// done in ~2.5 s. The duplicate costs one more small request, and only when the first is slow.
    static func hedged<T: Sendable>(
        after delay: Duration,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: delay)
                return try await operation()
            }
            var firstError: Error?
            while let result = await group.nextResult() {
                switch result {
                case let .success(value):
                    group.cancelAll()
                    return value
                case let .failure(error):
                    // The sleeper's own cancellation is not a failure of the request.
                    if !(error is CancellationError) { firstError = firstError ?? error }
                }
            }
            throw firstError ?? CancellationError()
        }
    }
}
