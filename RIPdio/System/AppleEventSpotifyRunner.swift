import AppKit
import CoreServices
import RIPdioKit

/// Sends AppleScript to the Spotify Mac app. Every script runs on one private serial queue,
/// never the main thread, so a slow Spotify can't freeze the window. The permission questions
/// run on their own concurrent queue, never the scripts' one: an ask whose prompt macOS never
/// shows (RIPdio in the background) doesn't return, and once held every play, pause and state
/// read behind it forever. Compiled scripts are kept, since the state script runs every second.
final class AppleEventSpotifyRunner: SpotifyScripting, @unchecked Sendable {
    private static let bundleID = "com.spotify.client"
    private let queue = DispatchQueue(label: "app.ripdio.spotify-applescript", qos: .userInitiated)
    /// Concurrent: a stuck ask holds one thread, and a check without a prompt still answers.
    private let permissionQueue = DispatchQueue(label: "app.ripdio.spotify-permission", qos: .userInitiated,
                                                attributes: .concurrent)
    /// The fixed scripts only (`SpotifyScript.fixed`), so the cache stays six entries.
    /// Touched only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// macOS shows the prompt only for the active app.
    func canAskForPermission() async -> Bool {
        await MainActor.run { NSApp.isActive }
    }

    func permission(askIfNeeded: Bool) async -> AutomationPermission {
        await withCheckedContinuation { continuation in
            permissionQueue.async {
                let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
                guard let desc = target.aeDesc else { return continuation.resume(returning: .notDetermined) }
                // Blocks while macOS shows "RIPdio wants to control Spotify" (for good if it never
                // shows it); that's why this is off the main thread, off the scripts' queue and
                // outside any script's timeout. The engine stops waiting after 30 s.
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
            permissionQueue.async {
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
