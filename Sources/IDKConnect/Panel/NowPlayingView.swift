import KDEConnectKit
import SwiftUI

/// What is playing on the phone, with the controls that its player supports.
struct NowPlayingView: View {
  let player: PhonePlayer
  let control: (MediaCommand) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(player.title).fontWeight(.semibold)
          Text(nowPlayingSubtitle(player)).foregroundStyle(Color.quiet)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          if player.canGoPrevious { button("Previous", "backward.fill", .previous) }
          if player.isPlaying ? player.canPause : player.canPlay {
            button(player.isPlaying ? "Pause" : "Play", player.isPlaying ? "pause.fill" : "play.fill", .playPause)
          }
          if player.canGoNext { button("Next", "forward.fill", .next) }
        }
      }
      if player.canSeek, let length = player.length, player.position != nil { PositionSlider(player: player, length: length, control: control) }
      if let volume = player.volume { VolumeSlider(volume: volume, control: control) }
    }
    // Another player's or song's sliders start afresh.
    .id([player.name, player.title])
  }

  private func button(_ label: String, _ image: String, _ command: MediaCommand) -> some View {
    Button { control(command) } label: {
      Image(systemName: image).font(.system(size: 14)).frame(width: 32, height: 28).contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.primary)
    .accessibilityLabel("\(label) on device")
    .help(label)
  }
}

private struct PositionSlider: View {
  let player: PhonePlayer
  let length: Duration
  let control: (MediaCommand) -> Void
  @State private var held = HeldValue()
  @State private var isDragging = false

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let total = length / .seconds(1)
      let position = min(held.shown((player.position(at: context.date) ?? .zero) / .seconds(1), at: context.date), total)
      HStack(spacing: 8) {
        Text(timeText(.seconds(position)))
        Slider(value: Binding(get: { position }, set: { value in
          _ = held.drag(to: value, at: .now)
          // The keyboard and VoiceOver change it without dragging.
          if !isDragging { letGo() }
        }), in: 0...total) { isDragging = $0; if !$0 { letGo() } }
          .labelsHidden()
          .accessibilityLabel("Position")
          .accessibilityValue("\(timeText(.seconds(position))) of \(timeText(length))")
        Text(timeText(length))
      }
      .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.quiet)
    }
    .controlSize(.small)
    .onChange(of: player.positionDate) { held.reported() }
  }

  private func letGo() { if let value = held.release(at: .now) { control(.seek(.seconds(value))) } }
}

private struct VolumeSlider: View {
  let volume: Int
  let control: (MediaCommand) -> Void
  @State private var held = HeldValue()
  @State private var isDragging = false

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let value = held.shown(Double(volume), at: context.date)
      HStack(spacing: 8) {
        Image(systemName: "speaker.fill").accessibilityHidden(true)
        Slider(value: Binding(get: { value }, set: { value in
          if let value = held.drag(to: value, at: .now) { control(.volume(Int(value.rounded()))) }
          if !isDragging { letGo() }
        }), in: 0...100) { isDragging = $0; if !$0 { letGo() } }
          .labelsHidden()
          .accessibilityLabel("Device volume")
          .accessibilityValue("\(Int(value.rounded()))%")
        Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
      }
      .font(.system(size: 11)).foregroundStyle(Color.quiet)
    }
    .controlSize(.small)
    .onChange(of: volume) { held.reported() }
  }

  private func letGo() { if let value = held.release(at: .now) { control(.volume(Int(value.rounded()))) } }
}
