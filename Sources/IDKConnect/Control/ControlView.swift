import KDEConnectKit
import SwiftUI

struct ControlView: View {
  @Bindable var control: ControlModel
  let area: TrackpadArea

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if control.showsSteps { steps } else { trackpad }
      HStack(spacing: 8) {
        Button { control.press(.back) } label: { Label("Back", systemImage: "chevron.backward") }
        Button { control.press(.home) } label: { Label("Home", systemImage: "circle") }
        Button { control.press(.recents) } label: { Label("Recent apps", systemImage: "square.on.square").fixedSize() }
      }
      .buttonStyle(PanelButtonStyle()).disabled(!control.isConnected)
      HStack(spacing: 8) {
        Button("Lock pointer") { control.lock() }.keyboardShortcut("l").disabled(!control.isConnected || control.isLocked || control.showsSteps)
          .help("Hide this Mac's pointer and use the whole trackpad (Command-L)")
        Button("Not working?") { control.stop(); control.showsSteps = true }.disabled(control.showsSteps)
      }
      .buttonStyle(PanelButtonStyle())
    }
    .padding(14)
    .frame(minWidth: 360, minHeight: 320)
  }

  private var trackpad: some View {
    VStack(alignment: .leading, spacing: 8) {
      TrackpadAreaView(area: area)
        .overlay { hint.padding(12).allowsHitTesting(false).accessibilityHidden(true) }
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .overlay { if control.hasKeys, control.isInFront { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accent, lineWidth: 2).allowsHitTesting(false) } }
      if let text = control.notice ?? control.typingHint {
        Text(text).foregroundStyle(control.notice == nil ? Color.quiet : Color.warning).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var hint: some View {
    VStack(spacing: 4) {
      if !control.isConnected {
        Text("\(control.deviceName) isn't connected.")
      } else if control.isLocked {
        Text("Controlling \(control.deviceName).").fontWeight(.semibold)
        Text("Press Option-Esc to stop.")
      } else {
        Text("Drag to move. Double-click to tap.")
        if !control.hasKeys { Text("Click here, then type.") }
      }
    }
    .foregroundStyle(Color.quiet).multilineTextAlignment(.center)
  }

  private var steps: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("On the device").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
      Text("1. Open KDE Connect and choose this Mac.")
      Text("2. In its menu, open Plugin settings.")
      Text("3. Turn on Mouse receiver and Keyboard receiver.")
      Text("4. Allow Accessibility for KDE Connect if it asks. That lets it tap and type for you.")
      Spacer(minLength: 0)
      Button("Continue") { control.showsSteps = false }.buttonStyle(PanelButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
