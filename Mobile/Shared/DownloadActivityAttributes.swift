import ActivityKit
import Foundation

/// The downloads Live Activity, shared by the app (which starts and updates it) and the widget extension
/// (which draws it on the Lock Screen and in the Dynamic Island).
nonisolated struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case downloading, done, failed }

        /// The newest file coming in (or what just finished).
        var name: String
        /// 0…1 across everything coming in; nil while the size isn't known.
        var fraction: Double?
        var received: Int64
        var expected: Int64
        /// How many are downloading at once.
        var count: Int
        var phase: Phase
    }
}
