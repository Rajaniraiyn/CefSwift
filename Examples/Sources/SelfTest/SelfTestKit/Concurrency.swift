import CefKit
import Foundation

package func isPageClosed(_ error: Error?) -> Bool {
    if case .pageClosed? = error as? CefError { return true }
    return false
}

/// Runs `body`, giving up after `timeout`.
@MainActor
package func withTimeout<T: Sendable>(_ timeout: Duration, _ body: @escaping @MainActor () async throws -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { try? await body() }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        defer { group.cancelAll() }
        return await group.next() ?? nil
    }
}
