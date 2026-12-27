import KDEConnectKit
import SwiftUI

extension View {
  /// The popover is a moment behind when its content changes size. Without this, the content would be in its middle then, and seem to jump.
  func pinnedToTop() -> some View { frame(minHeight: 0, maxHeight: .infinity, alignment: .top) }
}

/// The panel under the menu bar icon.
struct PanelView: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let notice = model.startupNotice {
        HStack(alignment: .top, spacing: 8) {
          WarningText(text: notice)
          Spacer(minLength: 0)
          Button("Dismiss", systemImage: "xmark") { model.dismissStartupNotice() }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        Divider()
      }
      ForEach(model.filesNotices, id: \.self) { notice in
        HStack(alignment: .top, spacing: 8) {
          VStack(alignment: .leading, spacing: 8) {
            WarningText(text: notice.text)
            if case .kept(_, let folder) = notice { Button("Show in Finder") { model.showInFinder(folder) } }
          }
          Spacer(minLength: 0)
          Button("Dismiss", systemImage: "xmark") { model.dismiss(notice) }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        Divider()
      }
      if model.hasSeenWelcome, let version = model.updates.available {
        HStack {
          Text("Version \(version) is available").fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("See what's new") { model.showUpdate() }
        }
        Divider()
      }
      if !model.handovers.isEmpty {
        ForEach(model.handovers) { HandoverView(model: model, handover: $0) }
        Divider()
      }
      switch model.screen {
      case .welcome: WelcomeView(model: model)
      case .addDevice: AddDeviceView(model: model)
      case .pairing(let device): PairingView(model: model, device: device).id(device.id)
      case .device(let device): DeviceView(model: model, device: device)
      }
      if model.hasSeenWelcome {
        Divider()
        HStack {
          if case .device = model.screen { Button("Add device") { model.isAddingDevice = true } }
          Spacer()
          Button("Settings…") { model.openSettings() }
        }
        .buttonStyle(.borderless).foregroundStyle(.primary).fontWeight(.medium)
      }
    }
    .font(.system(size: 13))
    .padding(18)
    .frame(width: 340, alignment: .leading)
    .contentShape(.rect)
    // The Esc key: the list of devices first, then the panel. Not if a text field has a use for it.
    .background { Button("Close") { if model.isChoosingDevice { model.isChoosingDevice = false } else { model.closePanel() } }.keyboardShortcut(.cancelAction).focusable(false).opacity(0).accessibilityHidden(true) }
    .onDrop(of: [.fileURL, .url, .text], delegate: PanelDrop(model: model))
  }
}
