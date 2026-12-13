import Foundation
import VaneCore

struct VaneUIState {
    var config: VaneConfig
    var snapshot: ThermalSnapshot
    var decision: ControlDecision
    var helperStatus: HelperStatus
    var history: [TelemetrySamplePoint]
}

@MainActor
protocol VaneUIActionHandling: AnyObject {
    func currentUIState() -> VaneUIState
    func applyConfig(_ newConfig: VaneConfig)
    func applyTimedOverride(mode: String, minutes: Int?)
    func clearTimedOverride()
    func restoreAppleAutomatic()
    func installPrivilegedHelper()
    func uninstallPrivilegedHelper()
    func openConsole()
    func quitApplication()
    func resetProfilesToTopologyDefaults()
    func resetSchedulesToTopologyDefaults()
}
