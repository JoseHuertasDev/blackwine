// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import CoreGraphics
import Testing

@Suite("Wine window activation")
struct WineWindowActivationTests {
    private func process(_ pid: Int32, _ name: String) -> WinePrefixProcess {
        WinePrefixProcess(pid: pid, executablePath: name, commandLine: name, winePrefix: "/prefix")
    }

    private func window(_ pid: Int32, level: Int = 0, alpha: Double = 1, width: Double = 1286) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: level,
         kCGWindowAlpha as String: alpha, kCGWindowBounds as String: ["Width": width, "Height": 730.0]]
    }

    @Test func dockTargetsFrontWindowEvenWhenGameAndLauncherAreBothOpen() {
        let processes = [process(1, "launcher.exe"), process(2, "game.exe"), process(3, "explorer.exe")]
        let result = WineWindowActivation(processes: processes, windows: [
            window(4), window(3), window(1, level: 1000), window(1, alpha: 0), window(1, width: 0),
            window(2), window(1),
        ])
        #expect(result.hasVisibleWindow)
        #expect(result.targets == [2])
    }

    @Test func hiddenLauncherIsTheOnlyTargetEvenWithStartWrappers() {
        let result = WineWindowActivation(
            processes: [process(1, "launcher.exe"), process(2, "start.exe"), process(3, "explorer.exe")],
            windows: []
        )
        #expect(!result.hasVisibleWindow)
        #expect(result.targets == [1])
    }

    @Test func topmostProgressWindowCountsAsVisible() {
        let result = WineWindowActivation(processes: [process(1, "launcher.exe")], windows: [
            window(1, level: Int(CGWindowLevelForKey(.dockWindow)) + 1),
        ])
        #expect(result.hasVisibleWindow)
        #expect(result.targets == [1])
    }

    @Test func otherDesktopIsResolvedByWineWithoutActivatingAnArbitraryHelper() {
        let result = WineWindowActivation(
            processes: [process(1, "launcher.exe"), process(2, "game.exe"), process(3, "explorer.exe")],
            windows: [window(1, level: 1000), window(4)]
        )
        #expect(!result.hasVisibleWindow)
        #expect(result.frontPID == nil)
        #expect(result.targets == [1, 2])
    }
}
