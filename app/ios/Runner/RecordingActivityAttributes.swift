import ActivityKit
import Foundation

/// Only the recording status and timer are visible outside the unlocked app.
@available(iOS 16.2, *)
struct RecordingActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let label: String
    let startedAt: Date
    let pausedAt: Date?
  }
}
