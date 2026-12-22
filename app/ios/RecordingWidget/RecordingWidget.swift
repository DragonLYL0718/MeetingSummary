import ActivityKit
import SwiftUI
import WidgetKit

@main
struct RecordingWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
      HStack(spacing: 12) {
        symbol(context)
          .font(.title2)
          .frame(width: 46, height: 46)
          .background(Color.white.opacity(0.1), in: Circle())
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: "MeetingSummary")
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.75))
          Text(verbatim: context.state.label)
            .font(.headline)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
        timer(context)
          .font(.title2.weight(.semibold))
          .frame(width: 110)
      }
      .padding(16)
      .foregroundStyle(.white)
      .activityBackgroundTint(Color(red: 0.08, green: 0.09, blue: 0.14))
      .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack {
            symbol(context)
            Text(verbatim: context.state.label)
              .font(.headline)
              .lineLimit(1)
          }
        }
        DynamicIslandExpandedRegion(.trailing) {
          timer(context)
            .font(.headline)
            .frame(width: 92)
        }
        DynamicIslandExpandedRegion(.bottom) {
          Text(verbatim: "MeetingSummary")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      } compactLeading: {
        symbol(context)
      } compactTrailing: {
        timer(context)
          .font(.caption2.weight(.semibold))
          .frame(width: 52)
      } minimal: {
        symbol(context)
      }
      .keylineTint(context.state.pausedAt == nil ? .red : .orange)
    }
  }

  private func symbol(_ context: ActivityViewContext<RecordingActivityAttributes>) -> some View {
    let recording = context.state.pausedAt == nil
    return Image(systemName: recording ? "waveform" : "pause.fill")
      .foregroundStyle(recording ? Color.red : Color.orange)
      .accessibilityLabel(Text(verbatim: context.state.label))
  }

  private func timer(_ context: ActivityViewContext<RecordingActivityAttributes>) -> some View {
    // SwiftUI advances this timer while the app is suspended, without periodic pushes.
    Text(timerInterval: context.state.startedAt...Date.distantFuture,
         pauseTime: context.state.pausedAt, countsDown: false)
      .monospacedDigit()
      .multilineTextAlignment(.trailing)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
  }
}
