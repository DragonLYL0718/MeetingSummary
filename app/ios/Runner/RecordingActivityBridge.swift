import ActivityKit
import AppIntents
import Flutter
import Foundation

@MainActor
enum RecordingActivityBridge {
  private static var channel: FlutterMethodChannel?
  private static var shortcutRequestedAt: Date?

  static func register(with messenger: FlutterBinaryMessenger) {
    let bridge = FlutterMethodChannel(name: "meeting_summary/recording_activity", binaryMessenger: messenger)
    channel = bridge
    if #available(iOS 16.2, *) {
      // The process may have terminated before the last recording was closed.
      RecordingLiveActivity.end()
    }
    bridge.setMethodCallHandler { call, result in
      switch call.method {
      case "takeShortcut":
        // Consume each request once. Never replay a stale shortcut when a device is unlocked later.
        let requested = shortcutRequestedAt
        shortcutRequestedAt = nil
        result(requested.map { -$0.timeIntervalSinceNow < 30 } ?? false)
      case "start", "update":
        if #available(iOS 16.2, *),
           let args = call.arguments as? [String: Any],
           let elapsedMs = args["elapsedMs"] as? Int,
           let label = args["label"] as? String,
           let paused = args["paused"] as? Bool {
          let now = Date()
          let state = RecordingActivityAttributes.ContentState(
            label: label,
            startedAt: now.addingTimeInterval(-Double(elapsedMs) / 1000),
            pausedAt: paused ? now : nil
          )
          RecordingLiveActivity.show(state, start: call.method == "start")
        }
        result(nil)
      case "end":
        if #available(iOS 16.2, *) { RecordingLiveActivity.end() }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func requestRecording() {
    // On cold launch the library and Flutter navigator may not be ready yet.
    shortcutRequestedAt = Date()
    channel?.invokeMethod("shortcut", arguments: nil)
  }
}

@available(iOS 16.2, *)
@MainActor
private enum RecordingLiveActivity {
  private typealias Session = Activity<RecordingActivityAttributes>
  private static var pending: Task<Void, Never>?

  // Preserve command order across async ActivityKit updates, including rapid pause/resume.
  private static func enqueue(_ operation: @escaping @MainActor () async -> Void) {
    let previous = pending
    pending = Task {
      await previous?.value
      await operation()
    }
  }

  static func show(_ state: RecordingActivityAttributes.ContentState, start: Bool) {
    enqueue {
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      let content = ActivityContent(state: state, staleDate: nil)
      if start {
        do {
          _ = try Session.request(attributes: RecordingActivityAttributes(), content: content)
        } catch {
          // The user can still record when the system declines a Live Activity.
          NSLog("Could not show recording Live Activity: %@", error.localizedDescription)
        }
      } else {
        for activity in Session.activities { await activity.update(content) }
      }
    }
  }

  static func end() {
    enqueue {
      for activity in Session.activities { await activity.end(nil, dismissalPolicy: .immediate) }
    }
  }
}

@available(iOS 16.0, *)
struct StartRecordingIntent: AppIntent {
  static var title: LocalizedStringResource = "Start recording"
  static var openAppWhenRun: Bool { true }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

  @MainActor
  func perform() async throws -> some IntentResult {
    RecordingActivityBridge.requestRecording()
    return .result()
  }
}

@available(iOS 16.0, *)
struct RecordingShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: StartRecordingIntent(),
      phrases: [
        "Start recording in \(.applicationName)",
        "Record a meeting with \(.applicationName)",
      ],
      shortTitle: "Start recording",
      systemImageName: "mic.fill"
    )
  }
}
