import Foundation

enum AdmissionGate:String {
    case available
    case busy = "provider_busy"
    case denied = "provider_denied"
    case unknown = "provider_check"
    case cancelled

    // A provider may keep counting the previous stream for a few seconds after closing it.
    // Probe metadata only. Never open a second stream to check availability.
    @MainActor
    static func wait(check:() async throws -> ProviderSummary,
                     pause:() async throws -> Void) async -> Self {
        let start = ContinuousClock.now
        var busy = false
        for attempt in 0...5 {
            do {
                try Task.checkCancellation()
                if attempt > 0 { try await pause() }
                try Task.checkCancellation()
                if start.duration(to:.now) > .seconds(13) { return busy ? .busy:.unknown }
                let state = try await check()
                try Task.checkCancellation()
                if !state.playable { return .denied }
                if !state.busy { return .available }
                busy = true
            } catch is CancellationError { return .cancelled }
            catch let fault as Problem where fault.code == "provider_denied" { return .denied }
            catch { return busy ? .busy:.unknown }
        }
        return .busy
    }
}
