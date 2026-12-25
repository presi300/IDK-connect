/// Why a paired device isn't connected.
public enum Diagnosis: Sendable, Equatable { case noNetwork, localNetworkDenied, portsInUse, identityMismatch, notAnswering }

/// What is known to be wrong at the moment.
struct Conditions: Sendable, Equatable {
  var hasNetwork = true
  var localNetworkDenied = false
  var portsInUse = false
  var identityMismatch = false

  /// The first check that fails. Nothing detected means only that the device didn't answer.
  var diagnosis: Diagnosis {
    if !hasNetwork { return .noNetwork }
    if localNetworkDenied { return .localNetworkDenied }
    if portsInUse { return .portsInUse }
    if identityMismatch { return .identityMismatch }
    return .notAnswering
  }
}
