import AppKit
import KDEConnectKit
import SwiftUI

/// Files on their way, and those that just arrived or didn't.
struct TransferView: View {
  let model: AppModel
  let transfer: Transfer

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if case .failed(let error) = transfer.state {
        WarningText(text: "\(transferTitle(transfer)). \(transferProblem(error))")
        HStack(spacing: 8) {
          if transfer.direction == .toDevice { Button("Try again") { Task { await model.retry(transfer) } } }
          if error == .noAccessToDownloads {
            Button("Open settings") {
              NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
            }
          }
          if !transfer.saved.isEmpty { showInFinder }
          Button("Dismiss") { Task { await model.remove(transfer) } }
        }
        .buttonStyle(PanelButtonStyle())
      } else {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(transferTitle(transfer)).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          if !transfer.state.isOver { Button("Cancel") { Task { await model.cancel(transfer) } }.buttonStyle(.borderless).accessibilityLabel("Cancel \(transferTitle(transfer))") }
        }
        if transfer.state == .running {
          Group {
            if let fraction = transfer.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
          }
          .tint(Color.link).labelsHidden().accessibilityLabel(transferTitle(transfer)).accessibilityValue(transferAmount(transfer))
          Text(transferAmount(transfer)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.quiet).accessibilityHidden(true)
        }
        if transfer.state == .done, !transfer.saved.isEmpty { showInFinder.buttonStyle(PanelButtonStyle()) }
      }
    }
  }

  private var showInFinder: some View { Button("Show in Finder") { model.open(.files(transfer.saved)) } }
}

/// A file that Finder is getting. Finder has the button that stops it.
struct CopyView: View {
  let copy: FileCopy

  private var title: String { "Downloading \(copy.name)" }
  private var amount: String { amountText(copy.bytes, of: copy.total) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).lineLimit(1).truncationMode(.middle)
      ProgressView(value: copy.total > 0 ? min(1, Double(copy.bytes) / Double(copy.total)) : 0)
        .tint(Color.link).labelsHidden().accessibilityLabel(title).accessibilityValue(amount)
      Text(amount).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.quiet).accessibilityHidden(true)
    }
  }
}

/// Takes files, links and text that are dragged onto the panel.
struct PanelDrop: DropDelegate {
  let model: AppModel

  func validateDrop(info: DropInfo) -> Bool { model.canShare && Shared(NSPasteboard(name: .drag)) != nil }
  func dropEntered(info: DropInfo) { model.isDraggingOver = true }
  func dropExited(info: DropInfo) { model.isDraggingOver = false }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
  func performDrop(info: DropInfo) -> Bool {
    model.isDraggingOver = false
    return model.drop(NSPasteboard(name: .drag))
  }
}
