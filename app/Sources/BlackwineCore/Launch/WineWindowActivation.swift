// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// Use the same window selection for a Dock reopen and the library's Open action.
public struct WineWindowActivation {
    let candidates: [Int32]
    let frontPID: Int32?
    public var hasVisibleWindow: Bool { frontPID != nil }

    public init(processes: [WinePrefixProcess]) {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        self.init(processes: processes, windows: windows)
    }

    init(processes: [WinePrefixProcess], windows: [[String: Any]]) {
        // start.exe belongs to the session for cleanup but cannot show a window.
        let pids = processes.filter {
            $0.programName != "start.exe" && !PrefixProcessInspector.isBackgroundService($0)
        }.map(\.pid)
        candidates = pids
        // WindowServer returns front-to-back order. Wine places topmost launch
        // dialogs just above the Dock. Status items and menus sit above that.
        let highestLevel = Int(CGWindowLevelForKey(.dockWindow)) + 1
        frontPID = windows.lazy.compactMap { entry -> Int32? in
            guard let pid = entry[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let layer = entry[kCGWindowLayer as String] as? Int, (0...highestLevel).contains(layer),
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double, width > 1,
                  let height = bounds["Height"] as? Double, height > 1 else { return nil }
            return pid
        }.first
    }

    // Off-Space and hidden windows look alike to Core Graphics. Let the Wine
    // driver distinguish them instead of activating a windowless helper.
    var targets: [Int32] { frontPID.map { [$0] } ?? candidates }

    @MainActor
    public func activate(inPrefix prefixPath: String) {
        guard !targets.isEmpty else { return }
        for pid in targets {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            NSApplication.shared.yieldActivation(to: app)
            if pid == frontPID { app.activate(from: .current, options: []) }
        }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("WineHostAppDidActivateNotification"),
            object: nil,
            userInfo: [
                "ActivatingAppPID": NSNumber(value: ProcessInfo.processInfo.processIdentifier),
                "ActivatingAppPrefix": prefixPath,
                "ActivatingAppConfigDir": prefixPath,
                "ActivatingAppTargets": targets.map { NSNumber(value: $0) },
            ],
            deliverImmediately: true
        )
    }
}
