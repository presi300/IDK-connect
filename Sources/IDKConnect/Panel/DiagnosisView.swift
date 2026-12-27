import AppKit
import KDEConnectKit
import SwiftUI

/// What was checked, and which check failed.
struct DiagnosisView: View {
  let diagnosis: Diagnosis

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      // Unchecked rows are left out: they would only raise questions.
      ForEach(checkRows(for: diagnosis).filter { $0.status != .notChecked }, id: \.title) { row in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Image(systemName: row.status == .ok ? "checkmark" : "exclamationmark")
            .fontWeight(.bold)
            .foregroundStyle(row.status == .ok ? Color.accent : Color.warning)
            .frame(width: 16)
            .accessibilityLabel(row.status == .ok ? "OK" : "Problem")
          VStack(alignment: .leading, spacing: 2) {
            Text(row.title).fontWeight(row.status == .failed ? .semibold : .regular)
            if let advice = row.advice { Text(advice).foregroundStyle(Color.quiet) }
          }
          .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
      }
      if diagnosis == .localNetworkDenied {
        Button("Open Local Network settings") {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
        }
        .buttonStyle(PanelButtonStyle(isMain: true))
      }
    }
  }
}
