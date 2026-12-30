// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import Testing

@Suite("Agent CLI links")
struct AgentIntegrationInstallerTests {
    private let fm = FileManager.default
    private let bin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let executable = URL(fileURLWithPath: "/usr/bin/true")
    private var alias: URL { bin.appendingPathComponent("blackwine") }
    private var ctl: URL { bin.appendingPathComponent("blackwinectl") }

    private func install() throws {
        try AgentIntegrationInstaller.installCLISymlink(installDirectory: bin, sourceBinary: executable)
    }

    private var installed: Bool {
        AgentIntegrationInstaller.status(installDirectory: bin, sourceBinary: executable).isInstalledOnPath
    }

    @Test("A conflict on the second name leaves the first name and existing contents untouched")
    func preflightBothNames() throws {
        try fm.createDirectory(at: ctl, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        let userFile = ctl.appendingPathComponent("notes")
        let contents = Data("keep".utf8)
        try contents.write(to: userFile)
        #expect(throws: BlackwineError.self) { try install() }
        #expect(try fm.contentsOfDirectory(atPath: bin.path) == ["blackwinectl"])
        #expect(try Data(contentsOf: userFile) == contents)
    }

    @Test("An executable user file is neither an installed link nor replaceable")
    func preserveExecutable() throws {
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        try fm.copyItem(at: executable, to: alias)
        try fm.createSymbolicLink(at: ctl, withDestinationURL: executable)
        #expect(!installed)
        #expect(throws: BlackwineError.self) { try install() }
        #expect(try alias.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true)
    }

    @Test("Foreign and dangling symlinks are preserved", arguments: ["/usr/bin/false", "missing"])
    func preserveOtherLinks(destination: String) throws {
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        try fm.createSymbolicLink(at: alias, withDestinationURL: executable)
        try fm.createSymbolicLink(atPath: ctl.path, withDestinationPath: destination)
        #expect(!installed)
        #expect(throws: BlackwineError.self) { try install() }
        #expect(try fm.destinationOfSymbolicLink(atPath: ctl.path) == destination)
    }

    @Test("Installation completes a partial pair and preserves equivalent relative links on retry")
    func idempotentInstallation() throws {
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        try fm.createSymbolicLink(at: ctl, withDestinationURL: executable)
        #expect(!installed)
        try install()
        #expect(installed)

        try fm.removeItem(at: alias)
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "blackwinectl")
        try install()
        #expect(installed)
        #expect(try fm.destinationOfSymbolicLink(atPath: alias.path) == "blackwinectl")
    }
}
