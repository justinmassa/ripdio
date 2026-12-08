import AppKit
import CoreServices
import RIPdioKit

/// Sends AppleScript to the Spotify Mac app. Every Apple Event, and the permission question,
/// runs on one private serial queue, never the main thread, so a slow Spotify can't freeze
/// the window. Compiled scripts are kept, since the state script runs every second.
final class AppleEventSpotifyRunner: SpotifyScripting, @unchecked Sendable {
    private static let bundleID = "com.spotify.client"
    private let queue = DispatchQueue(label: "app.ripdio.spotify-applescript", qos: .userInitiated)
    /// The fixed scripts only (`SpotifyScript.fixed`), so the cache stays five entries.
    /// Touched only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    func permission(askIfNeeded: Bool) async -> AutomationPermission {
        await withCheckedContinuation { continuation in
            queue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
                guard let desc = target.aeDesc else { return continuation.resume(returning: .notDetermined) }
                // Blocks while macOS shows "RIPdio wants to control Spotify"; that's why this is
                // off the main thread and outside any script's timeout.
                let status = AEDeterminePermissionToAutomateTarget(
                    desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), askIfNeeded)
                switch Int(status) {
                case Int(noErr): continuation.resume(returning: .granted)
                case Int(errAEEventNotPermitted): continuation.resume(returning: .denied)
                // errAEEventWouldRequireUserConsent, or procNotFound when Spotify isn't open.
                default: continuation.resume(returning: .notDetermined)
                }
            }
        }
    }

    /// A just-launched Spotify answers "no such process" (-600) until it handles Apple Events.
    /// Asking without a prompt never shows one.
    func acceptsEvents() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
                guard let desc = target.aeDesc else { return continuation.resume(returning: false) }
                let status = AEDeterminePermissionToAutomateTarget(
                    desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
                continuation.resume(returning: Int(status) != Int(procNotFound))
            }
        }
    }

    func run(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let script: NSAppleScript
                if let cached = self.compiled[source] {
                    script = cached
                } else {
                    guard let made = NSAppleScript(source: source) else {
                        return continuation.resume(throwing: SpotifyScriptError.failed(code: -2700))
                    }
                    var compileError: NSDictionary?
                    guard made.compileAndReturnError(&compileError) else {
                        return continuation.resume(throwing: Self.error(compileError))
                    }
                    if SpotifyScript.fixed.contains(source) { self.compiled[source] = made }
                    script = made
                }
                // `tell application "Spotify"` would open Spotify (visibly) if it quit while this
                // script waited its turn. Check again right before sending.
                guard self.isRunning() else { return continuation.resume(throwing: SpotifyScriptError.notRunning) }
                var runError: NSDictionary?
                let result = script.executeAndReturnError(&runError)
                if let runError { return continuation.resume(throwing: Self.error(runError)) }
                continuation.resume(returning: result.stringValue ?? "")
            }
        }
    }

    private static func error(_ info: NSDictionary?) -> SpotifyScriptError {
        let code = (info?[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -2700
        return SpotifyScriptError(code: code)
    }
}
