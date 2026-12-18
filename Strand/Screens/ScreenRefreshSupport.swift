import Foundation

/// The data generation a screen's load tasks key on. `repositoryGeneration` is
/// `Repository.refreshSeq` (the published counterpart of `publishedGeneration`); on iOS
/// `settledGeneration` is the coordinator's settled generation. Both share one monotonic scale.
func screenDataGeneration(repositoryGeneration: Int, settledGeneration: Int = 0) -> Int {
    max(repositoryGeneration, settledGeneration)
}

/// Captures the key an async screen load started under. A result commits only while the same key
/// is still current and the task has not been cancelled.
struct ScreenLoadAttempt<Key: Equatable>: Equatable {
    let key: Key
    init(_ key: Key) { self.key = key }
    func accepts(_ current: Key, cancelled: Bool = false) -> Bool {
        !cancelled && key == current
    }
}

/// Awaits the coordinator's joinable pull run when a coordinator is available; otherwise falls
/// back to a repository cache refresh (macOS roots and previews without the coordinator object).
@MainActor
func performScreenPullRefresh(repo: Repository, coordinator: RefreshCoordinator?) async {
    if let coordinator {
        _ = await coordinator.refresh(reason: .pull)
    } else {
        await repo.refresh()
    }
}
