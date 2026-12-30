// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing

@Suite("BlackwineCore")
struct BlackwineCoreTests {
    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    @Test("PEMachine supports ARM64, ARM64EC, x64, and x86")
    func peMachineSupport() {
        #expect(PEMachine(rawMachine: 0x014c) == .x86)
        #expect(PEMachine(rawMachine: 0x8664) == .x64)
        #expect(PEMachine(rawMachine: 0xaa64) == .arm64)
        #expect(PEMachine(rawMachine: 0xa641) == .arm64ec)
        #expect(PEMachine.x86.isSupportedByBlackwine)
        #expect(PEMachine.x64.isSupportedByBlackwine)
        #expect(PEMachine.arm64.isSupportedByBlackwine)
        #expect(PEMachine.arm64ec.isSupportedByBlackwine)
        #expect(!PEMachine.unknown.isSupportedByBlackwine)
    }

    @Test("WindowsEntryClassifier distinguishes installers from portable executables")
    func classifierHeuristics() {
        let msi = WindowsEntryClassifier.classify(URL(fileURLWithPath: "/tmp/app_setup.msi"))
        #expect(msi.kind == .msiInstaller)
        #expect(msi.isInstaller)

        let nppSetup = WindowsEntryClassifier.classify(URL(fileURLWithPath: "/tmp/npp.8.7.Installer.x64.exe"))
        #expect(nppSetup.kind == .exeInstaller)
        #expect(nppSetup.isInstaller)

        let sevenZipFM = home.appendingPathComponent(".blackwine/targets/7zip/x/x64/7zFM.exe")
        if FileManager.default.fileExists(atPath: sevenZipFM.path) {
            let analysis = WindowsEntryClassifier.classify(sevenZipFM)
            #expect(analysis.kind == .portableExecutable)
            #expect(analysis.peInfo?.machine == .x64)
            #expect(analysis.peInfo?.subsystem == .gui)
        }
    }

    @Test("PEIconExtractor extracts real icons from 7zFM.exe and notepad++.exe")
    func realIconExtraction() throws {
        let targets = [
            home.appendingPathComponent(".blackwine/targets/7zip/x/x64/7zFM.exe"),
            home.appendingPathComponent(".blackwine/targets/notepadpp/x/x64/notepad++.exe"),
        ]
        for exe in targets {
            guard FileManager.default.fileExists(atPath: exe.path) else { continue }
            let extracted = try PEIconExtractor.extract(from: exe)
            #expect(extracted.width >= 16)
            #expect(extracted.height >= 16)
            #expect(extracted.icnsData.prefix(4) == Data("icns".utf8))
            #expect(extracted.icnsData.count > 1024)
            #expect(extracted.pngData.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
            let src = CGImageSourceCreateWithData(extracted.pngData as CFData, nil)
            let decoded = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            #expect(decoded != nil)
            #expect((decoded?.width ?? 0) >= 256)
        }
    }

    @Test("WindowsShortcutParser decodes MS-SHLLINK LocalBasePath")
    func parseSyntheticLnk() {
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x4C // HeaderSize = 76
        let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                              0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
        for i in 0..<16 { bytes[4 + i] = clsid[i] }
        bytes[20] = 0x02 // HasLinkInfo

        let pathBytes = Array("C:\\Program Files\\7-Zip\\7zFM.exe\0".utf8)
        let infoHeaderSize: UInt32 = 28
        let infoSize = infoHeaderSize + UInt32(pathBytes.count)
        var linkInfo = [UInt8](repeating: 0, count: Int(infoSize))
        func putU32(_ arr: inout [UInt8], _ o: Int, _ v: UInt32) {
            arr[o] = UInt8(v & 0xFF)
            arr[o + 1] = UInt8((v >> 8) & 0xFF)
            arr[o + 2] = UInt8((v >> 16) & 0xFF)
            arr[o + 3] = UInt8((v >> 24) & 0xFF)
        }
        putU32(&linkInfo, 0, infoSize)
        putU32(&linkInfo, 4, infoHeaderSize)
        putU32(&linkInfo, 8, 0x01) // VolumeIDAndLocalBasePath
        putU32(&linkInfo, 16, infoHeaderSize) // LocalBasePathOffset
        for i in 0..<pathBytes.count { linkInfo[Int(infoHeaderSize) + i] = pathBytes[i] }

        bytes.append(contentsOf: linkInfo)
        let url = URL(fileURLWithPath: "/tmp/7-Zip File Manager.lnk")
        let parsed = WindowsShortcutParser.parse(data: Data(bytes), shortcutURL: url)
        #expect(parsed != nil)
        #expect(parsed?.displayName == "7-Zip File Manager")
        #expect(parsed?.targetWindowsPath == "C:\\Program Files\\7-Zip\\7zFM.exe")

        let prefix = WinePrefix(name: "Test", path: URL(fileURLWithPath: "/tmp/prefix"))
        let rel = parsed.flatMap { WindowsShortcutParser.resolveInPrefix($0.targetWindowsPath, prefix: prefix) }
        #expect(rel == "Program Files/7-Zip/7zFM.exe")
    }

    @Test("WindowsShortcutParser strips Wine's counted NUL terminator from StringData")
    func parseWineWrittenLnkStrings() {
        // Wine's IShellLink::Save writes CountCharacters = lstrlenW + 1 (terminator included),
        // exactly as msiexec does for GravityMark's "GravityMark 1.90.lnk".
        var bytes = [UInt8](repeating: 0, count: 76)
        bytes[0] = 0x4C
        let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                              0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
        for i in 0..<16 { bytes[4 + i] = clsid[i] }
        bytes[20] = 0x08 | 0x10 | 0x20 | 0x80 // RelativePath | WorkingDir | Arguments | Unicode
        func appendCounted(_ s: String) {
            let units = Array((s + "\0").utf16)
            bytes.append(UInt8(units.count & 0xFF))
            bytes.append(UInt8(units.count >> 8))
            for u in units {
                bytes.append(UInt8(u & 0xFF))
                bytes.append(UInt8(u >> 8))
            }
        }
        appendCounted("Browser.exe")
        appendCounted("C:\\Program Files\\GravityMark\\bin\\")
        appendCounted("-root browser/ ../browser.zip")

        let url = URL(fileURLWithPath: "/tmp/GravityMark 1.90.lnk")
        let parsed = WindowsShortcutParser.parse(data: Data(bytes), shortcutURL: url)
        #expect(parsed?.targetWindowsPath == "C:\\Program Files\\GravityMark\\bin\\Browser.exe")
        #expect(parsed?.workingDirectory == "C:\\Program Files\\GravityMark\\bin\\")
        #expect(parsed?.arguments == "-root browser/ ../browser.zip")
        #expect(AppInstaller.parseShortcutArguments(parsed?.arguments) == ["-root", "browser/", "../browser.zip"])
        #expect(AppInstaller.parseShortcutArguments("-root browser/ ../browser.zip\0") == ["-root", "browser/", "../browser.zip"])

        let prefix = WinePrefix(name: "Test", path: URL(fileURLWithPath: "/tmp/prefix"))
        #expect(parsed.flatMap { AppInstaller.shortcutWorkingDirectory($0, prefix: prefix) } == "Program Files/GravityMark/bin")

        // Real msiexec-written GravityMark shortcut (when installed locally).
        let realPrefix = home.appendingPathComponent("Library/Application Support/blackwine/Prefixes/gravitymark-EFEA01A6")
        let realLnk = realPrefix.appendingPathComponent(
            "drive_c/users/\(NSUserName())/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/GravityMark/GravityMark 1.90.lnk")
        guard let real = WindowsShortcutParser.parse(realLnk) else { return }
        #expect(real.targetWindowsPath == "C:\\Program Files\\GravityMark\\bin\\Browser.exe")
        #expect(real.arguments == "-root browser/ ../browser.zip")
        #expect(real.workingDirectory == "C:\\Program Files\\GravityMark\\bin\\")
    }

    @Test("AppCompatibility sanitizes NULs and fixes Tellusim Browser's swallowed archive argument")
    func tellusimBrowserArguments() {
        #expect(AppCompatibility.sanitize(["-root", "browser/", "../browser.zip\0"]) == ["-root", "browser/", "../browser.zip"])
        #expect(AppCompatibility.sanitize(["\0", "", "a"]) == ["", "a"])

        #expect(AppCompatibility.tellusimBrowserArguments(["-root", "browser/", "../browser.zip"])
            == ["../browser.zip", "-root", "browser/"])
        #expect(AppCompatibility.tellusimBrowserArguments(["-v", "-port", "8080", "-root", "browser/", "x.zip", "-d"])
            == ["x.zip", "-v", "-port", "8080", "-root", "browser/", "-d"])
        #expect(AppCompatibility.tellusimBrowserArguments(["../browser.zip", "-root", "browser/"])
            == ["../browser.zip", "-root", "browser/"])

        // Real GravityMark binary (when installed locally): the quirk must match Browser.exe only.
        let bin = home.appendingPathComponent(
            "Library/Application Support/blackwine/Prefixes/gravitymark-EFEA01A6/drive_c/Program Files/GravityMark/bin")
        let browser = bin.appendingPathComponent("Browser.exe")
        guard FileManager.default.fileExists(atPath: browser.path) else { return }
        #expect(AppCompatibility.isTellusimBrowser(browser))
        #expect(!AppCompatibility.isTellusimBrowser(bin.appendingPathComponent("GravityMark.exe")))
        let adjusted = AppCompatibility.adjust(arguments: ["-root", "browser/", "../browser.zip\0"], executable: browser)
        #expect(adjusted.arguments == ["../browser.zip", "-root", "browser/"])
        #expect(adjusted.notes.count == 1)
    }

    @Test("WineBackend uses the shortcut working directory when it exists")
    func workingDirectoryResolution() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-wd-\(UUID().uuidString)", isDirectory: true)
        let exeDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: exeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var app = WindowsApp(name: "T", folder: exeDir, executableRelativePath: "t.exe")
        #expect(WineBackend.resolvedWorkingDirectory(for: app).standardizedFileURL.path == exeDir.standardizedFileURL.path)
        app.workingDirectory = tmp
        #expect(WineBackend.resolvedWorkingDirectory(for: app) == tmp)
        app.workingDirectory = tmp.appendingPathComponent("missing", isDirectory: true)
        #expect(WineBackend.resolvedWorkingDirectory(for: app).standardizedFileURL.path == exeDir.standardizedFileURL.path)

        // Library entries written before `workingDirectory` existed still decode.
        let legacy = #"{"id":"8FDFA21E-1B89-47C5-9CF2-53C2457DF646","name":"G","kind":"application","folder":"file:///tmp/","executableRelativePath":"a.exe","arguments":[],"environment":{},"graphics":{"frameGeneration":false,"metalFXUpscaling":false,"metalHUD":false,"preferMetal4":true,"profile":"maximum","syncMode":"automatic"},"notes":"","dateAdded":"2026-12-16T14:54:14Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WindowsApp.self, from: Data(legacy.utf8))
        #expect(decoded.workingDirectory == nil)
    }

    @Test("HostIntegration xdg-open shim maps localhost URLs to 127.0.0.1 and prepends PATH")
    func hostURLOpener() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bw-bin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let helpers = try #require(HostIntegration.ensureURLOpener(in: dir))
        let script = helpers.appendingPathComponent("xdg-open")
        #expect(FileManager.default.isExecutableFile(atPath: script.path))
        #expect(HostIntegration.path(prepending: helpers, to: "/usr/bin:\(helpers.path):/bin") == "\(helpers.path):/usr/bin:/bin")
        #expect(HostIntegration.path(prepending: helpers, to: nil).hasPrefix(helpers.path + ":/usr/bin"))

        // Run the shim's rewrite logic with `open` replaced by `echo`.
        let probe = dir.appendingPathComponent("probe.sh")
        try HostIntegration.urlOpenerScript.replacingOccurrences(of: "exec /usr/bin/open", with: "echo")
            .write(to: probe, atomically: true, encoding: .utf8)
        func rewrite(_ url: String) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [probe.path, url]
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            p.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(try rewrite("http://localhost:62828/index.html") == "http://127.0.0.1:62828/index.html")
        #expect(try rewrite("http://localhost") == "http://127.0.0.1")
        #expect(try rewrite("http://localhost/a?b=1") == "http://127.0.0.1/a?b=1")
        #expect(try rewrite("http://localhostevil.com/") == "http://localhostevil.com/")
        #expect(try rewrite("https://localhost:8443/") == "https://localhost:8443/")
        #expect(try rewrite("https://tellusim.com/?r=http://localhost:1") == "https://tellusim.com/?r=http://localhost:1")
        #expect(try rewrite("/Users/x/file.pdf") == "/Users/x/file.pdf")
    }

    @Test("MacAppShortcutGenerator builds a valid .app bundle with extracted PE icon")
    func generateMacShortcut() throws {
        let exe = home.appendingPathComponent(".blackwine/targets/notepadpp/x/x64/notepad++.exe")
        guard FileManager.default.fileExists(atPath: exe.path) else { return }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("bw-shortcut-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let app = WindowsApp(
            name: "Notepad++",
            kind: .application,
            folder: exe.deletingLastPathComponent(),
            executableRelativePath: exe.lastPathComponent
        )
        let generated = try MacAppShortcutGenerator.generate(
            for: app,
            in: tempDir,
            iconCacheDirectory: tempDir.appendingPathComponent("cache", isDirectory: true)
        )
        let plistURL = generated.appBundleURL.appendingPathComponent("Contents/Info.plist")
        let icnsURL = generated.appBundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        let execURL = generated.appBundleURL.appendingPathComponent("Contents/MacOS/notepad")

        #expect(FileManager.default.fileExists(atPath: plistURL.path))
        #expect(FileManager.default.fileExists(atPath: icnsURL.path))
        #expect(FileManager.default.isExecutableFile(atPath: execURL.path))
        let icnsData = try Data(contentsOf: icnsURL)
        #expect(icnsData.prefix(4) == Data("icns".utf8))
    }

    @Test("WineBackend discovers native ARM64 runtime with FEX and sets FEX AOT env")
    func discoverLocalArm64Runtime() throws {
        let devRuntime = home.appendingPathComponent(".blackwine/runtime")
        guard FileManager.default.fileExists(atPath: devRuntime.appendingPathComponent("bin/wine").path) else { return }

        let backend = WineBackend()
        let runtime = backend.discoverRuntime(probeVersion: true)
        #expect(runtime != nil)
        #expect(runtime?.isNativeArm64 == true)
        #expect(runtime?.hasFEXArm64EC == true)
        #expect(runtime?.hasFEXWoW64 == true)

        if let runtime {
            let prefix = WinePrefix(name: "Test", path: URL(fileURLWithPath: "/tmp/bw-env-test"))
            let env = backend.baseEnvironment(prefix: prefix, runtime: runtime)
            #expect(env["FEX_ENABLECODECACHINGWIP"] == "1")
            #expect(env["FEX_TSOENABLED"] == "1")
            #expect(env["ROSETTA_ADVERTISE_AVX"] == nil)

            let initCmd = try backend.initializePrefixCommand(prefix: prefix, runtime: runtime)
            #expect(initCmd.environment["WINE_NO_WAIT_WINDOW"] == "1")
            #expect(initCmd.environment["WINEDLLOVERRIDES"] == (runtime.hasWineGecko ? "mscoree=" : "mscoree,mshtml="))
        }
    }

    @Test("WindowsEntryClassifier strips attached Setup/Installer suffixes and WineBackend propagates app identity")
    func appIdentityAndSuggestedNames() throws {
        #expect(WindowsEntryClassifier.suggestedName(for: URL(fileURLWithPath: "/tmp/SteamSetup.exe")) == "Steam")
        #expect(WindowsEntryClassifier.suggestedName(for: URL(fileURLWithPath: "/tmp/GravityMark_1.90_x64.msi")) == "GravityMark")
        #expect(WindowsEntryClassifier.suggestedName(for: URL(fileURLWithPath: "/tmp/Setup.exe")) == "Setup")

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-id-\(UUID().uuidString)", isDirectory: true)
        let prefixDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let runtimeDir = tmp.appendingPathComponent("rt", isDirectory: true)
        let appDir = tmp.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data().write(to: prefixDir.appendingPathComponent("system.reg"))
        try FileManager.default.createDirectory(at: runtimeDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let fakeWine = runtimeDir.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: fakeWine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let targetExe = home.appendingPathComponent(".blackwine/targets/7zip/x/x64/7zFM.exe")
        guard FileManager.default.fileExists(atPath: targetExe.path) else { return }

        let runtime = WineRuntime(
            source: .custom,
            root: runtimeDir,
            wineBinary: fakeWine,
            version: "12.0",
            architectures: [.arm64]
        )
        let prefix = WinePrefix(name: "Test", path: prefixDir)
        let backend = WineBackend()
        let app = WindowsApp(
            name: "7-Zip",
            kind: .application,
            folder: targetExe.deletingLastPathComponent(),
            executableRelativePath: targetExe.lastPathComponent,
            prefixID: prefix.id
        )
        let cmd = try backend.launchCommand(for: app, prefix: prefix, runtime: runtime)
        #expect(cmd.environment["WINE_NO_WAIT_WINDOW"] == "1")
        #expect(cmd.environment["BLACKWINE_APP_NAME"] == "7-Zip")
        #expect(cmd.environment["BLACKWINE_APP_CATEGORY"] == "public.app-category.utilities")

        let msiCmd = try AppInstaller.setupCommand(
            installer: URL(fileURLWithPath: "/tmp/GravityMark_1.90_x64.msi"),
            prefix: prefix,
            runtime: runtime,
            backend: backend
        )
        #expect(msiCmd.environment["WINE_NO_WAIT_WINDOW"] == "1")
        #expect(msiCmd.environment["BLACKWINE_APP_NAME"] == "GravityMark")
    }

    @Test("FEXAOTService exports Windows FEX_APP_CACHE_LOCATION and WineBackend wires Mullion env cleanly")
    func fexCacheAndMullionDefaults() throws {
        let cacheDir = URL(fileURLWithPath: "/Users/test/Library/Caches/blackwine/fex", isDirectory: true)
        let fexEnv = FEXAOTService.environment(cacheDirectory: cacheDir)
        #expect(fexEnv["FEX_APP_CACHE_LOCATION"] == "Z:\\Users\\test\\Library\\Caches\\blackwine\\fex\\")
        #expect(fexEnv["FEX_ENABLECODECACHINGWIP"] == "1")
        #expect(fexEnv["FEX_TSOENABLED"] == "1")

        let sixteenGiB: UInt64 = 16 * 1024 * 1024 * 1024
        let thirtyTwoGiB: UInt64 = 32 * 1024 * 1024 * 1024
        #expect(WineBackend.recommendedKeepMemoryMB(physicalMemoryBytes: sixteenGiB, profile: .balanced) == nil)
        #expect(WineBackend.recommendedKeepMemoryMB(physicalMemoryBytes: sixteenGiB, profile: .maximum) == nil)
        #expect(WineBackend.recommendedKeepMemoryMB(physicalMemoryBytes: sixteenGiB, profile: .powerSaver) == nil)
        #expect(WineBackend.recommendedKeepMemoryMB(physicalMemoryBytes: thirtyTwoGiB, profile: .maximum) == nil)

        #expect(LogLevel.errors.mullionLogLevel == "error")
        #expect(LogLevel.standard.mullionLogLevel == "warn")
        #expect(LogLevel.verbose.mullionLogLevel == "info")
        #expect(LogLevel.errors.wineDebug == "-all,err+seh,err+module")
        #expect(LogLevel.standard.wineDebug == "-all,err+seh,err+module,err+virtual")
        #expect(LogLevel.verbose.wineDebug == "fixme-all,+loaddll,+seh")

        let targetExe = home.appendingPathComponent(".blackwine/targets/7zip/x/x64/7zFM.exe")
        guard FileManager.default.fileExists(atPath: targetExe.path) else { return }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-mullion-\(UUID().uuidString)", isDirectory: true)
        let prefixDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let runtimeDir = tmp.appendingPathComponent("rt", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data().write(to: prefixDir.appendingPathComponent("system.reg"))
        let userReg = prefixDir.appendingPathComponent("user.reg")
        try "WINE REGISTRY Version 2\n".write(to: userReg, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: runtimeDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let fakeWine = runtimeDir.appendingPathComponent("bin/wine")
        try Data("#!/bin/sh\n".utf8).write(to: fakeWine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let runtime = WineRuntime(
            source: .custom,
            root: runtimeDir,
            wineBinary: fakeWine,
            version: "12.0",
            architectures: [.arm64],
            hasDXMT: true,
            hasDXMTD3D12: true,
            hasMetal4: true
        )
        let prefix = WinePrefix(name: "Test", path: prefixDir)
        let backend = WineBackend()
        var app = WindowsApp(
            name: "Game",
            kind: .game,
            folder: targetExe.deletingLastPathComponent(),
            executableRelativePath: targetExe.lastPathComponent,
            prefixID: prefix.id,
            graphics: GraphicsSettings(profile: .maximum, preferMetal4: true, metalFXUpscaling: false)
        )

        let cmdNoUpscale = try backend.launchCommand(for: app, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(cmdNoUpscale.environment["MULLION_METALFX_SPATIAL_SWAPCHAIN"] == nil)
        #expect(cmdNoUpscale.environment["DXMT_METALFX_SPATIAL_SWAPCHAIN"] == nil)
        #expect(cmdNoUpscale.environment["MULLION_LOG_LEVEL"] == "warn")
        #expect(try String(contentsOf: userReg, encoding: .utf8) == "WINE REGISTRY Version 2\n")

        app.graphics.metalFXUpscaling = true
        let cmdWithUpscale = try backend.launchCommand(for: app, prefix: prefix, runtime: runtime, logLevel: .verbose)
        #expect(cmdWithUpscale.environment["MULLION_METALFX_SPATIAL_SWAPCHAIN"] == "1")
        #expect(cmdWithUpscale.environment["MULLION_LOG_LEVEL"] == "info")
        #expect(cmdWithUpscale.environment["BLACKWINE_CHILD_CATEGORY"] == "public.app-category.games")
    }

    @Test("PrefixManager upgrades legacy Wine font smoothing to ClearType without altering Retina or DPI")
    func fontSmoothingClearTypeDefaults() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-fonts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let userReg = tmp.appendingPathComponent("user.reg")
        let stockWineReg = """
        WINE REGISTRY Version 2

        [Control Panel\\\\Desktop] 1797435318
        "FontSmoothing"="2"
        "FontSmoothingGamma"=dword:00000000
        "FontSmoothingOrientation"=dword:00000001
        "FontSmoothingType"=dword:00000001

        """
        try stockWineReg.write(to: userReg, atomically: true, encoding: .utf8)
        let prefix = WinePrefix(name: "FontTest", path: tmp)

        #expect(PrefixManager.ensureFontSmoothingDefaults(in: prefix) == true)
        let upgraded = try String(contentsOf: userReg, encoding: .utf8)
        #expect(upgraded.contains("\"FontSmoothing\"=\"2\""))
        #expect(upgraded.contains("\"FontSmoothingType\"=dword:00000002"))
        #expect(upgraded.contains("\"FontSmoothingOrientation\"=dword:00000001"))
        #expect(upgraded.contains("\"FontSmoothingGamma\"=dword:00000578"))
        #expect(!upgraded.contains("RetinaMode"))
        #expect(!upgraded.contains("LogPixels"))

        // Idempotent on second call.
        #expect(PrefixManager.ensureFontSmoothingDefaults(in: prefix) == false)

        // Respects explicit user opt-out ("FontSmoothing"="0").
        let optedOut = """
        WINE REGISTRY Version 2

        [Control Panel\\\\Desktop] 1797435318
        "FontSmoothing"="0"
        "FontSmoothingType"=dword:00000001

        """
        try optedOut.write(to: userReg, atomically: true, encoding: .utf8)
        #expect(PrefixManager.ensureFontSmoothingDefaults(in: prefix) == false)
        let afterOptOut = try String(contentsOf: userReg, encoding: .utf8)
        #expect(afterOptOut.contains("\"FontSmoothing\"=\"0\""))
        #expect(afterOptOut.contains("\"FontSmoothingType\"=dword:00000001"))
    }

    @Test("AppInstaller detects game launchers and MacAppShortcutGenerator marks games for Game Mode")
    func launcherDetectionAndGameModeShortcut() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-gamemode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let steamExe = tmp.appendingPathComponent("steam.exe")
        let epicExe = tmp.appendingPathComponent("EpicGamesLauncher.exe")
        let eaLauncherExe = tmp.appendingPathComponent("EALauncher.exe")
        let regularExe = tmp.appendingPathComponent("7zFM.exe")
        try Data().write(to: steamExe)
        try Data().write(to: epicExe)
        try Data().write(to: eaLauncherExe)
        try Data().write(to: regularExe)

        #expect(AppInstaller.detectKind(executableURL: steamExe) == .game)
        #expect(AppInstaller.detectKind(executableURL: epicExe) == .game)
        #expect(AppInstaller.detectKind(executableURL: eaLauncherExe) == .game)
        #expect(AppInstaller.detectKind(executableURL: regularExe) == .application)

        let gameApp = WindowsApp(
            name: "Steam",
            kind: .game,
            folder: tmp,
            executableRelativePath: "steam.exe"
        )
        // Supply a disposable host input explicitly so the test never discovers
        // an installed BlackWine or depends on a development fallback script.
        let generated = try MacAppShortcutGenerator.generate(
            for: gameApp,
            in: tmp.appendingPathComponent("Apps", isDirectory: true),
            iconCacheDirectory: tmp.appendingPathComponent("Icons", isDirectory: true),
            fallbackICNSURL: nil,
            hostExecutablePath: "/usr/bin/true"
        )
        let plistData = try Data(contentsOf: generated.appBundleURL.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        #expect(plist?["LSApplicationCategoryType"] as? String == "public.app-category.games")
        #expect(plist?["LSSupportsGameMode"] as? Bool == true)
        #expect(plist?["GCSupportsGameMode"] as? Bool == true)
    }

    @Test("PrefixManager.clearStaleCrashMarkers removes .crash files while preserving other Temp files")
    func clearStaleCrashMarkers() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-crash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let tempDir = tmp
            .appendingPathComponent("drive_c/users/steamuser/AppData/Local/Temp", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let crashLower = tempDir.appendingPathComponent("riftbreaker_win_release.exe.crash")
        let crashUpper = tempDir.appendingPathComponent("Game.CRASH")
        let unrelatedLog = tempDir.appendingPathComponent("game.log")
        try Data("crash".utf8).write(to: crashLower)
        try Data("crash".utf8).write(to: crashUpper)
        try Data("keep".utf8).write(to: unrelatedLog)

        let prefix = WinePrefix(name: "CrashTest", path: tmp)
        #expect(PrefixManager.clearStaleCrashMarkers(in: prefix) == 2)
        #expect(!FileManager.default.fileExists(atPath: crashLower.path))
        #expect(!FileManager.default.fileExists(atPath: crashUpper.path))
        #expect(FileManager.default.fileExists(atPath: unrelatedLog.path))
        #expect(PrefixManager.clearStaleCrashMarkers(in: prefix) == 0)
    }

    @Test("WineBackend.endSessionCommand builds graceful wineboot shutdown arguments")
    func endSessionCommand() {
        let prefix = WinePrefix(name: "Game", path: URL(fileURLWithPath: "/tmp/bw-prefix"))
        let runtime = WineRuntime(
            source: .custom,
            root: URL(fileURLWithPath: "/tmp/bw-runtime"),
            wineBinary: URL(fileURLWithPath: "/tmp/bw-runtime/bin/wine"),
            version: "12.0",
            architectures: [.arm64]
        )
        let backend = WineBackend()

        let gentle = backend.endSessionCommand(prefix: prefix, runtime: runtime)
        #expect(gentle.executable == runtime.wineBinary)
        #expect(gentle.arguments == ["wineboot", "--end-session", "--shutdown"])
        #expect(gentle.environment["WINEPREFIX"] == prefix.path.path)
        #expect(gentle.waitsForChildProcesses == false)

        let forced = backend.endSessionCommand(prefix: prefix, runtime: runtime, force: true)
        #expect(forced.arguments == ["wineboot", "--end-session", "--shutdown", "--force"])
    }

    @Test("AppInstaller prefers Desktop shortcut name over Start Menu and installer stem")
    func desktopShortcutNameWinsOverStartMenu() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-desktop-lnk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefixDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let prefix = WinePrefix(name: "SteamSetup", path: prefixDir)
        let steamDir = prefix.driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true)
        let desktopDir = prefix.driveC.appendingPathComponent("users/Public/Desktop", isDirectory: true)
        let startMenuDir = prefix.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs/Steam", isDirectory: true)
        try FileManager.default.createDirectory(at: steamDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: startMenuDir, withIntermediateDirectories: true)

        let before = AppInstaller.snapshot(of: prefix)

        // Minimal valid x64 GUI PE executable so PEInspector accepts steam.exe.
        var pe = [UInt8](repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A // MZ
        pe[0x3C] = 0x80 // e_lfanew = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45; pe[0x82] = 0x00; pe[0x83] = 0x00 // PE\0\0
        pe[0x84] = 0x64; pe[0x85] = 0x86 // Machine = AMD64 (0x8664)
        pe[0x94] = 0xF0; pe[0x95] = 0x00 // SizeOfOptionalHeader = 240
        pe[0x96] = 0x22; pe[0x97] = 0x00 // Characteristics = EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE
        pe[0x98] = 0x0B; pe[0x99] = 0x02 // OptionalHeader Magic = PE32+ (0x020B)
        pe[0xDC] = 0x02; pe[0xDD] = 0x00 // Subsystem = WINDOWS_GUI (2)
        try Data(pe).write(to: steamDir.appendingPathComponent("steam.exe"))

        func makeLnk(target: String) -> Data {
            var bytes = [UInt8](repeating: 0, count: 76)
            bytes[0] = 0x4C
            let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                                  0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
            for i in 0..<16 { bytes[4 + i] = clsid[i] }
            bytes[20] = 0x02 // HasLinkInfo
            let pathBytes = Array((target + "\0").utf8)
            let infoHeaderSize: UInt32 = 28
            let infoSize = infoHeaderSize + UInt32(pathBytes.count)
            var linkInfo = [UInt8](repeating: 0, count: Int(infoSize))
            func putU32(_ arr: inout [UInt8], _ o: Int, _ v: UInt32) {
                arr[o] = UInt8(v & 0xFF)
                arr[o + 1] = UInt8((v >> 8) & 0xFF)
                arr[o + 2] = UInt8((v >> 16) & 0xFF)
                arr[o + 3] = UInt8((v >> 24) & 0xFF)
            }
            putU32(&linkInfo, 0, infoSize)
            putU32(&linkInfo, 4, infoHeaderSize)
            putU32(&linkInfo, 8, 0x01)
            putU32(&linkInfo, 16, infoHeaderSize)
            for i in 0..<pathBytes.count { linkInfo[Int(infoHeaderSize) + i] = pathBytes[i] }
            bytes.append(contentsOf: linkInfo)
            return Data(bytes)
        }

        let targetPath = "C:\\Program Files (x86)\\Steam\\steam.exe"
        try makeLnk(target: targetPath).write(to: desktopDir.appendingPathComponent("Steam.lnk"))
        try makeLnk(target: targetPath).write(to: startMenuDir.appendingPathComponent("Launch Steam Client.lnk"))

        let after = AppInstaller.snapshot(of: prefix)
        let candidates = AppInstaller.detectInstalledCandidates(before: before, after: after, prefix: prefix)
        #expect(candidates.count == 1)
        #expect(candidates[0].desktopShortcutName == "Steam")
        #expect(candidates[0].shortcutName == "Steam")
        #expect(AppInstaller.isDesktopShortcut(desktopDir.appendingPathComponent("Steam.lnk")))
        #expect(!AppInstaller.isDesktopShortcut(startMenuDir.appendingPathComponent("Launch Steam Client.lnk")))
    }

    @Test("WineBackend disables mshtml without Gecko, locates winemono-support.msi, and detects EA Burn installer")
    func monoAndGeckoOverrides() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-mono-gecko-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let rtRoot = tmp.appendingPathComponent("runtime", isDirectory: true)
        let binDir = rtRoot.appendingPathComponent("bin", isDirectory: true)
        let msiDir = rtRoot.appendingPathComponent("share/wine/mono/wine-mono-11.3.0/support", isDirectory: true)
        let pfxDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let appDir = tmp.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: msiDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pfxDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let fakeWine = binDir.appendingPathComponent("wine")
        try Data("#!/bin/sh\n".utf8).write(to: fakeWine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)
        try Data().write(to: pfxDir.appendingPathComponent("system.reg"))
        let msiFile = msiDir.appendingPathComponent("winemono-support.msi")
        try Data("msi".utf8).write(to: msiFile)

        var pe = [UInt8](repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A
        pe[0x3C] = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45
        pe[0x84] = 0x64; pe[0x85] = 0x86
        pe[0x94] = 0xF0
        pe[0x96] = 0x22
        pe[0x98] = 0x0B; pe[0x99] = 0x02
        pe[0xDC] = 0x02

        let regularExe = appDir.appendingPathComponent("regular.exe")
        try Data(pe).write(to: regularExe)
        let eaBurnExe = appDir.appendingPathComponent("EAappInstaller.exe")
        var burnData = Data(pe)
        burnData.append("WixBundleProviderKey".data(using: .utf16LittleEndian)!)
        burnData.append("EA app".data(using: .utf16LittleEndian)!)
        burnData.append("Electronic Arts".data(using: .utf16LittleEndian)!)
        try burnData.write(to: eaBurnExe)

        let runtime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: rtRoot.appendingPathComponent("bin/wine"),
            version: "12.0",
            architectures: [.arm64],
            hasWineMono: true,
            hasWineGecko: false
        )
        let prefix = WinePrefix(name: "Test", path: pfxDir)
        let backend = WineBackend()

        #expect(WineBackend.wineMonoSupportMSI(in: rtRoot)?.resolvingSymlinksInPath().path == msiFile.resolvingSymlinksInPath().path)
        let monoCmd = backend.installWineMonoSupportCommand(prefix: prefix, runtime: runtime)
        #expect(monoCmd?.arguments == ["msiexec", "/i", WineBackend.windowsPath(for: msiFile), "/qn"])
        #expect(monoCmd?.environment["WINEDLLOVERRIDES"] == "mshtml=")

        let appWithCustomEnv = WindowsApp(
            name: "Custom",
            folder: appDir,
            executableRelativePath: "regular.exe",
            environment: ["WINEDLLOVERRIDES": "winemenubuilder.exe="]
        )
        let launchRegular = try backend.launchCommand(for: appWithCustomEnv, prefix: prefix, runtime: runtime)
        #expect(launchRegular.environment["WINEDLLOVERRIDES"] == "winemenubuilder.exe=;mshtml=")
        #expect(launchRegular.waitsForChildProcesses == true)

        let eaApp = WindowsApp(name: "EAapp", folder: appDir, executableRelativePath: "EAappInstaller.exe")
        let launchEA = try backend.launchCommand(for: eaApp, prefix: prefix, runtime: runtime)
        #expect(launchEA.waitsForChildProcesses == false)
    }

    @Test("WindowsShortcutParser resolves Wine user.WINEREPARSE placeholders and AppInstaller filters Package Cache")
    func wineReparseResolutionAndPackageCacheFilter() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-reparse-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefixDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let prefix = WinePrefix(name: "EAapp", path: prefixDir)
        let eaBase = prefix.driveC.appendingPathComponent("Program Files/Electronic Arts/EA Desktop", isDirectory: true)
        let versionedDir = eaBase.appendingPathComponent("13.841.1.6356/EA Desktop", isDirectory: true)
        let placeholderDir = eaBase.appendingPathComponent("EA Desktop?", isDirectory: true)
        let cacheDir = prefix.driveC.appendingPathComponent("ProgramData/Package Cache/{46d8ea80-1234}", isDirectory: true)
        let startMenuDir = prefix.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs/EA", isDirectory: true)

        try FileManager.default.createDirectory(at: versionedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: placeholderDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: startMenuDir, withIntermediateDirectories: true)

        let before = AppInstaller.snapshot(of: prefix)

        var pe = [UInt8](repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A
        pe[0x3C] = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45
        pe[0x84] = 0x64; pe[0x85] = 0x86
        pe[0x94] = 0xF0
        pe[0x96] = 0x22
        pe[0x98] = 0x0B; pe[0x99] = 0x02
        pe[0xDC] = 0x02
        try Data(pe).write(to: versionedDir.appendingPathComponent("EALauncher.exe"))
        try Data(pe).write(to: cacheDir.appendingPathComponent("EAappInstaller.exe"))

        // Build Wine user.WINEREPARSE IO_REPARSE_TAG_SYMLINK (0xA000000C, SYMLINK_FLAG_RELATIVE = 1).
        let targetUTF16 = Array("13.841.1.6356\\EA Desktop".utf16)
        var targetBytes = [UInt8]()
        for unit in targetUTF16 {
            targetBytes.append(UInt8(unit & 0xFF))
            targetBytes.append(UInt8((unit >> 8) & 0xFF))
        }
        var reparse = [UInt8](repeating: 0, count: 20)
        func put32(_ arr: inout [UInt8], _ o: Int, _ v: UInt32) {
            arr[o] = UInt8(v & 0xFF); arr[o + 1] = UInt8((v >> 8) & 0xFF)
            arr[o + 2] = UInt8((v >> 16) & 0xFF); arr[o + 3] = UInt8((v >> 24) & 0xFF)
        }
        func put16(_ arr: inout [UInt8], _ o: Int, _ v: UInt16) {
            arr[o] = UInt8(v & 0xFF); arr[o + 1] = UInt8((v >> 8) & 0xFF)
        }
        put32(&reparse, 0, 0xA000000C)
        put16(&reparse, 4, UInt16(12 + targetBytes.count))
        put16(&reparse, 8, 0)
        put16(&reparse, 10, UInt16(targetBytes.count))
        put16(&reparse, 12, UInt16(targetBytes.count))
        put16(&reparse, 14, 0)
        put32(&reparse, 16, 0x1)
        reparse.append(contentsOf: targetBytes)
        #expect(setxattr(placeholderDir.path, "user.WINEREPARSE", reparse, reparse.count, 0, XATTR_NOFOLLOW) == 0)

        var lnk = [UInt8](repeating: 0, count: 76)
        lnk[0] = 0x4C
        let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                              0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
        for i in 0..<16 { lnk[4 + i] = clsid[i] }
        lnk[20] = 0x02
        let lnkPathBytes = Array(("C:\\Program Files\\Electronic Arts\\EA Desktop\\EA Desktop\\EALauncher.exe\0").utf8)
        let infoHeader: UInt32 = 28
        let infoLen = infoHeader + UInt32(lnkPathBytes.count)
        var linkInfo = [UInt8](repeating: 0, count: Int(infoLen))
        put32(&linkInfo, 0, infoLen)
        put32(&linkInfo, 4, infoHeader)
        put32(&linkInfo, 8, 0x01)
        put32(&linkInfo, 16, infoHeader)
        for i in 0..<lnkPathBytes.count { linkInfo[Int(infoHeader) + i] = lnkPathBytes[i] }
        lnk.append(contentsOf: linkInfo)
        try Data(lnk).write(to: startMenuDir.appendingPathComponent("EA.lnk"))

        let resolved = WindowsShortcutParser.resolveInPrefix(
            "C:\\Program Files\\Electronic Arts\\EA Desktop\\EA Desktop\\EALauncher.exe",
            prefix: prefix
        )
        #expect(resolved == "Program Files/Electronic Arts/EA Desktop/13.841.1.6356/EA Desktop/EALauncher.exe")

        let after = AppInstaller.snapshot(of: prefix)
        let candidates = AppInstaller.detectInstalledCandidates(before: before, after: after, prefix: prefix)
        #expect(candidates.first?.relativePath == "Program Files/Electronic Arts/EA Desktop/13.841.1.6356/EA Desktop/EALauncher.exe")
        if let installerCandidate = candidates.first(where: { $0.relativePath.contains("Package Cache") }) {
            #expect(installerCandidate.score < 0)
        }
    }

    @Test("HostIntegration & WineBackend route custom launcher URL schemes and expose xdg-open in baseEnvironment")
    func protocolSchemeRoutingAndBasePath() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-scheme-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let otherDir = tmp.appendingPathComponent("other", isDirectory: true)
        let eaDir = tmp.appendingPathComponent("ea", isDirectory: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
        try "WINE REGISTRY Version 2\n".write(to: otherDir.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)
        try """
        WINE REGISTRY Version 2

        [Software\\\\Classes\\\\link2ea\\\\shell\\\\open\\\\command] 1797455040
        @="\\"C:\\\\Program Files\\\\Electronic Arts\\\\EA Desktop\\\\Link2EA.exe\\" \\"%1\\""
        """.write(to: eaDir.appendingPathComponent("system.reg"), atomically: true, encoding: .utf8)

        let otherPrefix = WinePrefix(name: "Other", path: otherDir)
        let eaPrefix = WinePrefix(name: "EAapp", path: eaDir)
        let matched = WineBackend.prefixHandlingProtocolScheme("link2ea", in: [otherPrefix, eaPrefix])
        #expect(matched?.id == eaPrefix.id)
        #expect(WineBackend.prefixHandlingProtocolScheme("unknown", in: [otherPrefix, eaPrefix]) == nil)

        #expect(HostIntegration.isExternalWindowsURL(URL(string: "link2ea://launchgame/123?a=1&b=2")!))
        #expect(HostIntegration.isExternalWindowsURL(URL(string: "origin2://auth?code=abc")!))
        #expect(!HostIntegration.isExternalWindowsURL(URL(string: "https://signin.ea.com/")!))
        #expect(!HostIntegration.isExternalWindowsURL(URL(string: "blackwine://open")!))
        #expect(!HostIntegration.isExternalWindowsURL(URL(fileURLWithPath: "/tmp/setup.exe")))

        let runtime = WineRuntime(
            source: .custom,
            root: tmp,
            wineBinary: tmp.appendingPathComponent("bin/wine"),
            version: "12.0",
            architectures: [.arm64]
        )
        let backend = WineBackend()
        let baseEnv = backend.baseEnvironment(prefix: eaPrefix, runtime: runtime)
        #expect(baseEnv["PATH"]?.split(separator: ":").first.map(String.init) == HostIntegration.defaultHelpersDirectory.path)

        let callbackURL = URL(string: "link2ea://launchgame/123?foo=1&bar=2")!
        let cmd = try backend.openProtocolURLCommand(callbackURL, prefix: eaPrefix, runtime: runtime)
        #expect(cmd.arguments == ["start", "link2ea://launchgame/123?foo=1&bar=2"])
        #expect(cmd.waitsForChildProcesses == false)
    }

    @Test("AppInstaller does not merge -recovery from App Recovery.lnk onto main Desktop EA.lnk")
    func desktopShortcutDoesNotInheritRecoveryArgs() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-recovery-lnk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let prefixDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let prefix = WinePrefix(name: "EAapp", path: prefixDir)
        let eaDir = prefix.driveC.appendingPathComponent("Program Files/Electronic Arts/EA Desktop/EA Desktop", isDirectory: true)
        let desktopDir = prefix.driveC.appendingPathComponent("users/Public/Desktop", isDirectory: true)
        let startMenuDir = prefix.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs/EA", isDirectory: true)
        try FileManager.default.createDirectory(at: eaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktopDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: startMenuDir, withIntermediateDirectories: true)

        let before = AppInstaller.snapshot(of: prefix)

        var pe = [UInt8](repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A
        pe[0x3C] = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45
        pe[0x84] = 0x64; pe[0x85] = 0x86
        pe[0x94] = 0xF0
        pe[0x96] = 0x22
        pe[0x98] = 0x0B; pe[0x99] = 0x02
        pe[0xDC] = 0x02
        try Data(pe).write(to: eaDir.appendingPathComponent("EALauncher.exe"))

        func makeLnk(target: String, args: String?) throws -> Data {
            var bytes = [UInt8](repeating: 0, count: 76)
            bytes[0] = 0x4C
            let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                                  0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]
            for i in 0..<16 { bytes[4 + i] = clsid[i] }
            var flags: UInt32 = 0x02 // HasLinkInfo
            if args != nil { flags |= 0x20 | 0x80 } // HasArguments | IsUnicode
            bytes[20] = UInt8(flags & 0xFF)

            let pathBytes = Array((target + "\0").utf8)
            let infoHeaderSize: UInt32 = 28
            let infoSize = infoHeaderSize + UInt32(pathBytes.count)
            var linkInfo = [UInt8](repeating: 0, count: Int(infoSize))
            func putU32(_ arr: inout [UInt8], _ o: Int, _ v: UInt32) {
                arr[o] = UInt8(v & 0xFF)
                arr[o + 1] = UInt8((v >> 8) & 0xFF)
                arr[o + 2] = UInt8((v >> 16) & 0xFF)
                arr[o + 3] = UInt8((v >> 24) & 0xFF)
            }
            putU32(&linkInfo, 0, infoSize)
            putU32(&linkInfo, 4, infoHeaderSize)
            putU32(&linkInfo, 8, 0x01)
            putU32(&linkInfo, 16, infoHeaderSize)
            for i in 0..<pathBytes.count { linkInfo[Int(infoHeaderSize) + i] = pathBytes[i] }
            bytes.append(contentsOf: linkInfo)

            if let args {
                let units = Array(args.utf16)
                bytes.append(UInt8(units.count & 0xFF))
                bytes.append(UInt8((units.count >> 8) & 0xFF))
                for u in units {
                    bytes.append(UInt8(u & 0xFF))
                    bytes.append(UInt8((u >> 8) & 0xFF))
                }
            }
            return Data(bytes)
        }

        let targetPath = "C:\\Program Files\\Electronic Arts\\EA Desktop\\EA Desktop\\EALauncher.exe"
        try makeLnk(target: targetPath, args: "-recovery").write(to: startMenuDir.appendingPathComponent("App Recovery.lnk"))
        try makeLnk(target: targetPath, args: nil).write(to: startMenuDir.appendingPathComponent("EA.lnk"))
        try makeLnk(target: targetPath, args: nil).write(to: desktopDir.appendingPathComponent("EA.lnk"))

        let after = AppInstaller.snapshot(of: prefix)
        let candidates = AppInstaller.detectInstalledCandidates(before: before, after: after, prefix: prefix)
        #expect(candidates.count == 1)
        #expect(candidates[0].desktopShortcutName == "EA")
        #expect(candidates[0].shortcutName == "EA")
        #expect(candidates[0].shortcutArguments.isEmpty)
    }

    @Test("WinePrefix.needsRuntimeUpdate triggers guarded wineboot --init when wine.inf mtime changes")
    func runtimeUpdateTriggersGuardedWineboot() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let rtRoot = tmp.appendingPathComponent("runtime", isDirectory: true)
        let shareDir = rtRoot.appendingPathComponent("share/wine", isDirectory: true)
        let pfxDir = tmp.appendingPathComponent("pfx", isDirectory: true)
        let netDir = pfxDir.appendingPathComponent("drive_c/windows/Microsoft.NET/Framework/v4.0.30319", isDirectory: true)
        try FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: netDir, withIntermediateDirectories: true)
        try Data().write(to: pfxDir.appendingPathComponent("system.reg"))
        try Data().write(to: netDir.appendingPathComponent("mscorlib.dll"))

        let wineInf = shareDir.appendingPathComponent("wine.inf")
        try Data("[Version]\n".utf8).write(to: wineInf)
        let attrs = try FileManager.default.attributesOfItem(atPath: wineInf.path)
        let mtime = UInt64((attrs[.modificationDate] as! Date).timeIntervalSince1970)

        let runtime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: rtRoot.appendingPathComponent("bin/wine"),
            version: "12.0",
            architectures: [.arm64]
        )
        let prefix = WinePrefix(name: "Steam", path: pfxDir)
        let stampURL = pfxDir.appendingPathComponent(".update-timestamp")

        try Data("\(mtime)\n".utf8).write(to: stampURL)
        #expect(prefix.needsRuntimeUpdate(for: runtime) == false)

        try Data("disable\n".utf8).write(to: stampURL)
        #expect(prefix.needsRuntimeUpdate(for: runtime) == false)

        try Data("\(mtime - 10)\n".utf8).write(to: stampURL)
        #expect(prefix.needsRuntimeUpdate(for: runtime) == true)

        let backend = WineBackend()
        var ran: [LaunchCommand] = []
        try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, _ in
            ran.append(cmd)
            return .exited(code: 0)
        }
        #expect(ran.count == 1)
        #expect(ran[0].arguments == ["wineboot", "--init"])
        #expect(ran[0].environment["WINEDLLOVERRIDES"] == "mscoree,mshtml=")
        #expect(ran[0].environment["WINE_NO_WAIT_WINDOW"] == "1")
    }

    @Test("PrefixProcessInspector classifies Wine background services vs interactive apps")
    func prefixProcessClassification() {
        let services = [
            WinePrefixProcess(pid: 1, executablePath: "/rt/wine", commandLine: "C:\\windows\\system32\\services.exe", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 2, executablePath: "/rt/wine", commandLine: "C:\\windows\\system32\\winedevice.exe", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 3, executablePath: "/rt/wine", commandLine: "C:\\Program Files\\EA\\EABackgroundService.exe -start", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 4, executablePath: "/rt/wine", commandLine: "C:\\Program Files\\EA\\EACefSubProcess.exe --type=renderer", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 5, executablePath: "/rt/wine", commandLine: "C:\\windows\\system32\\explorer.exe /desktop", winePrefix: "/pfx"),
        ]
        for proc in services {
            #expect(PrefixProcessInspector.isBackgroundService(proc) == true)
        }

        let interactive = [
            WinePrefixProcess(pid: 10, executablePath: "/rt/wine", commandLine: "C:\\Program Files (x86)\\Steam\\steam.exe", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 11, executablePath: "/rt/wine", commandLine: "C:\\Program Files (x86)\\Steam\\bin\\cef\\steamwebhelper.exe", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 12, executablePath: "/rt/wine", commandLine: "C:\\Program Files\\EA\\EADesktop.exe", winePrefix: "/pfx"),
            WinePrefixProcess(pid: 13, executablePath: "/rt/wine", commandLine: "\"C:\\Games\\Cyberpunk\\bin\\game.exe\" -fullscreen", winePrefix: "/pfx"),
        ]
        for proc in interactive {
            #expect(PrefixProcessInspector.isBackgroundService(proc) == false)
        }
    }

    @Test("PrefixProcessInspector finds and terminates processes scoped strictly to one WINEPREFIX")
    func prefixProcessDiscoveryAndTermination() throws {
        let uniquePrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-pfx-inspect-\(UUID().uuidString)", isDirectory: true)
        let otherPrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-pfx-other-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: uniquePrefix, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherPrefix, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: uniquePrefix)
            try? FileManager.default.removeItem(at: otherPrefix)
        }

        // Compile a tiny non-platform helper so KERN_PROCARGS2 exposes envp even with SIP enabled
        // (macOS strips envp from /bin/sleep and /bin/sh when SIP is active).
        let helperURL = uniquePrefix.appendingPathComponent("bw-sleep")
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        cc.arguments = ["-x", "c", "-", "-o", helperURL.path]
        let srcPipe = Pipe()
        cc.standardInput = srcPipe
        try cc.run()
        srcPipe.fileHandleForWriting.write(Data("#include <unistd.h>\nint main(void){sleep(30);return 0;}\n".utf8))
        try srcPipe.fileHandleForWriting.close()
        cc.waitUntilExit()
        #expect(cc.terminationStatus == 0)

        let targetProc = Process()
        targetProc.executableURL = helperURL
        targetProc.arguments = []
        var targetEnv = ProcessInfo.processInfo.environment
        targetEnv["WINEPREFIX"] = uniquePrefix.path
        targetProc.environment = targetEnv
        try targetProc.run()
        defer { if targetProc.isRunning { targetProc.terminate() } }

        // Spawn a second process whose argv mentions uniquePrefix but whose WINEPREFIX is otherPrefix.
        let decoyProc = Process()
        decoyProc.executableURL = helperURL
        decoyProc.arguments = ["WINEPREFIX=\(uniquePrefix.path)"]
        var decoyEnv = ProcessInfo.processInfo.environment
        decoyEnv["WINEPREFIX"] = otherPrefix.path
        decoyProc.environment = decoyEnv
        try decoyProc.run()
        defer { if decoyProc.isRunning { decoyProc.terminate() } }

        Thread.sleep(forTimeInterval: 0.15)

        let found = PrefixProcessInspector.processes(inPrefix: uniquePrefix.path)
        #expect(found.contains { $0.pid == targetProc.processIdentifier })
        #expect(!found.contains { $0.pid == decoyProc.processIdentifier })

        let killed = PrefixProcessInspector.terminateRemainingProcesses(inPrefix: uniquePrefix.path, grace: 1.0)
        #expect(killed >= 1)
        #expect(PrefixProcessInspector.processes(inPrefix: uniquePrefix.path).isEmpty)
        #expect(decoyProc.isRunning)
    }

    @Test("A shared Windows prefix keeps same-named launcher paths separate")
    func launcherPathIsolation() {
        let prefix = "/tmp/Portable"
        let exe = URL(fileURLWithPath: prefix + "/drive_c/Program Files/WWM/launcher.exe")
        func matches(_ command: String, prefixPath: String = "/tmp/Portable") -> Bool {
            let proc = WinePrefixProcess(pid: 42, executablePath: "/bin/wine", commandLine: command, winePrefix: prefixPath)
            return PrefixProcessInspector.matchesExecutable(proc, executable: exe, inPrefix: prefix)
        }
        #expect(matches(#"C:\Program Files\wwm\launcher.exe"#))
        #expect(matches(#""C:\Program Files\WWM\Launcher.exe" --show"#))
        #expect(matches(#"Z:\tmp\Portable\drive_c\Program Files\WWM\launcher.exe"#))
        #expect(!matches(#"C:\Program Files\other\launcher.exe"#))
        #expect(!matches("launcher.exe"))
        #expect(!matches(#"C:\Program Files\wwm\launcher.exe"#, prefixPath: "/tmp/Other"))
        #expect(!matches(#"C:\windows\system32\start.exe /wait C:\Program Files\wwm\launcher.exe"#))
    }

    @Test("Native Sony input is scoped to the Where Winds Meet product and publisher")
    func sonyCompatibility() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("launcher.exe")
        for (title, publisher, native) in [("Where Winds Meet", "Netease", true),
                                           ("Where Winds Meet", "Other", false), ("Other", "Netease", false)] {
            try "\(title)\0\(publisher)\0".data(using: .utf16LittleEndian)!.write(to: file)
            #expect(AppCompatibility.isWhereWindsMeetLauncher(file) == native)
        }
    }

    @Test("PrefixProcessInspector tracks and terminates only one app's process tree in a shared prefix")
    func prefixProcessInspectorProcessTreeIsolation() throws {
        let sharedPrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-shared-tree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedPrefix, withIntermediateDirectories: true)
        defer {
            PrefixProcessInspector.terminateRemainingProcesses(inPrefix: sharedPrefix.path, grace: 0.5)
            try? FileManager.default.removeItem(at: sharedPrefix)
        }

        // Compile a tiny non-platform helper so KERN_PROCARGS2 exposes envp even with SIP enabled.
        let helperURL = sharedPrefix.appendingPathComponent("bw-tree-helper")
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        cc.arguments = ["-x", "c", "-", "-o", helperURL.path]
        let srcPipe = Pipe()
        cc.standardInput = srcPipe
        try cc.run()
        let src = """
        #include <unistd.h>
        #include <string.h>
        int main(int argc, char **argv) {
            if (argc > 1 && strcmp(argv[1], "fork") == 0) {
                if (fork() == 0) { execl(argv[0], argv[0], "child", (char *)0); _exit(1); }
            }
            sleep(30);
            return 0;
        }
        """
        srcPipe.fileHandleForWriting.write(Data(src.utf8))
        try srcPipe.fileHandleForWriting.close()
        cc.waitUntilExit()
        #expect(cc.terminationStatus == 0)

        var sharedEnv = ProcessInfo.processInfo.environment
        sharedEnv["WINEPREFIX"] = sharedPrefix.path

        // App A spawns a child process inside the shared prefix.
        let appA = Process()
        appA.executableURL = helperURL
        appA.arguments = ["fork"]
        appA.environment = sharedEnv
        appA.standardOutput = FileHandle.nullDevice
        appA.standardError = FileHandle.nullDevice
        try appA.run()
        defer { if appA.isRunning { appA.terminate() } }

        // App B runs concurrently in the same shared prefix.
        let appB = Process()
        appB.executableURL = helperURL
        appB.arguments = []
        appB.environment = sharedEnv
        appB.standardOutput = FileHandle.nullDevice
        appB.standardError = FileHandle.nullDevice
        try appB.run()
        defer { if appB.isRunning { appB.terminate() } }

        let readyDeadline = Date().addingTimeInterval(2.0)
        while Date() < readyDeadline && PrefixProcessInspector.processes(inPrefix: sharedPrefix.path).count < 3 {
            Thread.sleep(forTimeInterval: 0.05)
        }

        let treeA = PrefixProcessInspector.processTreePIDs(rootedAt: appA.processIdentifier, inPrefix: sharedPrefix.path)
        #expect(treeA.contains(appA.processIdentifier))
        #expect(treeA.count == 2)
        #expect(!treeA.contains(appB.processIdentifier))
        #expect(PrefixProcessInspector.hasOtherInteractiveProcess(inPrefix: sharedPrefix.path, excludingPIDs: treeA))

        let killed = PrefixProcessInspector.terminateProcesses(pids: treeA, inPrefix: sharedPrefix.path, grace: 1.0)
        #expect(killed == 2)
        #expect(PrefixProcessInspector.processTreePIDs(rootedAt: appA.processIdentifier, inPrefix: sharedPrefix.path).isEmpty)
        #expect(appB.isRunning)
        #expect(!PrefixProcessInspector.hasOtherInteractiveProcess(
            inPrefix: sharedPrefix.path,
            excludingPIDs: [appB.processIdentifier]
        ))
    }

    @Test("LaunchSession.stop finishes cleanly even when parent exited and background child holds pipe open")
    func launchSessionStopDuringChildWait() throws {
        let uniquePrefix = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-session-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: uniquePrefix, withIntermediateDirectories: true)
        defer {
            PrefixProcessInspector.terminateRemainingProcesses(inPrefix: uniquePrefix.path, grace: 0.5)
            try? FileManager.default.removeItem(at: uniquePrefix)
        }

        // Parent exits immediately while a background child keeps stdout open.
        let cmd = LaunchCommand(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "sleep 30 &"],
            environment: ["WINEPREFIX": uniquePrefix.path],
            waitsForChildProcesses: true
        )
        let session = LaunchSession(command: cmd)
        try session.start()

        // Wait past the 1.5s readers wait so LaunchSession enters child-wait mode.
        Thread.sleep(forTimeInterval: 2.0)
        #expect(session.state.isRunning)

        let stopped = session.stop()
        #expect(stopped == true)
        let finalState = session.waitUntilExit(timeout: 2.0)
        #expect(!finalState.isRunning)
    }

    @Test("WineBackend forceStopPrefixCommand invokes wineserver -k9")
    func forceStopPrefixCommand() {
        let rtRoot = URL(fileURLWithPath: "/tmp/rt", isDirectory: true)
        let runtime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: rtRoot.appendingPathComponent("bin/wine"),
            version: "12.0",
            architectures: [.arm64]
        )
        let prefix = WinePrefix(name: "Test", path: URL(fileURLWithPath: "/tmp/pfx", isDirectory: true))
        let cmd = WineBackend().forceStopPrefixCommand(prefix: prefix, runtime: runtime)
        #expect(cmd.executable == runtime.wineserver)
        #expect(cmd.arguments == ["-k9"])
        #expect(cmd.environment["WINEPREFIX"] == prefix.path.path)
    }

    @Test("AppleSiliconGeneration classifies M1/M2/M3 vs M4+ accurately")
    func appleSiliconGenerationDetection() {
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M1") == .m1)
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M1 Max") == .m1)
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M2 Pro") == .m2)
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M3 Ultra") == .m3)
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M4") == .m4OrNewer)
        #expect(AppleSiliconGeneration.detect(brandString: "Apple M5 Max") == .m4OrNewer)
        #expect(AppleSiliconGeneration.detect(brandString: "Intel(R) Core(TM) i9") == .unknown)

        #expect(AppleSiliconGeneration.m1.usesPreM4Tuning == true)
        #expect(AppleSiliconGeneration.m2.usesPreM4Tuning == true)
        #expect(AppleSiliconGeneration.m3.usesPreM4Tuning == true)
        #expect(AppleSiliconGeneration.m4OrNewer.usesPreM4Tuning == false)
    }

    @Test("WineBackend applies M1/M2/M3 defaults, MetalFX FSR 3.1 builtin override, and Alloy FrameGen")
    func preM4DefaultsAndAlloyFrameGen() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-m1-\(UUID().uuidString)", isDirectory: true)
        let prefixDir = tmp.appendingPathComponent("prefix", isDirectory: true)
        let gameDir = tmp.appendingPathComponent("game", isDirectory: true)
        let rtRoot = tmp.appendingPathComponent("runtime", isDirectory: true)
        let rtBin = rtRoot.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rtBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let wineBin = rtBin.appendingPathComponent("wine")
        try Data("#!/bin/sh\n".utf8).write(to: wineBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineBin.path)
        try FileManager.default.createDirectory(at: prefixDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data("WINE REGISTRY Version 2\n".utf8).write(to: prefixDir.appendingPathComponent("system.reg"))

        let targetExe = gameDir.appendingPathComponent("Spider-Man.exe")
        var pe = Data(repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A // MZ
        pe[0x3C] = 0x80 // e_lfanew = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45; pe[0x82] = 0x00; pe[0x83] = 0x00 // PE\0\0
        pe[0x84] = 0x64; pe[0x85] = 0x86 // IMAGE_FILE_MACHINE_AMD64
        pe[0x94] = 0xF0; pe[0x95] = 0x00 // SizeOfOptionalHeader = 240
        pe[0x98] = 0x0B; pe[0x99] = 0x02 // PE32+ magic 0x020B
        try pe.write(to: targetExe)

        let runtime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: rtRoot.appendingPathComponent("bin/wine"),
            version: "12.0",
            architectures: [.arm64],
            hasDXMT: true,
            hasDXMTD3D12: true,
            hasMetal4: true,
            hasFidelityFXStandIn: true,
            hasAlloyFrameGen: true
        )
        let prefix = WinePrefix(name: "Test", path: prefixDir)
        let app = WindowsApp(
            name: "Spider Man",
            kind: .game,
            folder: gameDir,
            executableRelativePath: "Spider-Man.exe",
            prefixID: prefix.id,
            graphics: GraphicsSettings(profile: .maximum, preferMetal4: true, frameGeneration: true)
        )

        for gen in [AppleSiliconGeneration.m1, .m2, .m3] {
            let backend = WineBackend(hostSilicon: gen)
            let cmd = try backend.launchCommand(for: app, prefix: prefix, runtime: runtime, logLevel: .standard)
            #expect(cmd.environment["DXMT_ENABLE_METAL4"] == "0")
            #expect(cmd.environment["MULLION_D3D12_METAL4"] == "0")
            #expect(cmd.environment["MULLION_D3D12_RAYTRACING"] == "0")
            #expect(cmd.environment["MULLION_AIRCONV_SKIP"] == nil)
            #expect(cmd.environment["MULLION_M3_TRIM_MRT"] == nil)
            #expect(cmd.environment["MULLION_M3_STAGE_FENCES"] == nil)
            #expect(cmd.environment["DXMT_TEMP_O2"] == nil)
            #expect(cmd.environment["MULLION_D3D12_SINGLE_INSTANCE"] == "prepass")
            #expect(cmd.environment["MULLION_M3_MARKER_JOIN"] == "1")
            #expect(cmd.environment["MULLION_M3_TAIL_STAMPS"] == "1")
            #expect(cmd.environment["MULLION_M3_DEPTH_BATCH"] == "1")
            #expect(cmd.environment["MULLION_M3_ARCHIVE_IDLE"] == "1")
            #expect(cmd.environment["MULLION_PIPELINE_REPLAY_THREADS"] == "1")
            #expect(cmd.environment["MULLION_D3D12_PREDECODE_BUFFER_SRVS"] == "1")
            #expect(cmd.environment["MULLION_D3D12_PARALLEL_COMMANDS"] == "512")
            #expect(cmd.environment["MULLION_D3D12_ENCODE_THREADS"] == "4")
            #expect(cmd.environment["MULLION_D3D12_SPARSE_MASK"] == "1")
            #expect(cmd.environment["MULLION_D3D12_MASK_WEIGHTS"] == "1")
            #expect(cmd.environment["MULLION_D3D12_SIMD_SPHERE_BOUNDS"] == "1")
            #expect(cmd.environment["MULLION_D3D12_RECIPE_CACHE"] == "1")
            #expect(cmd.environment["MULLION_D3D12_UNIFORM_CASES"] == "1")
            #expect(cmd.environment["MULLION_D3D12_REUSE_TEXEL_ROWS"] == "1")
            #expect(cmd.environment["MULLION_D3D12_INTERVAL_BOUNDS"] == "1")
            #expect(cmd.environment["MULLION_FRAME_PACING"] == "1")
            #expect(cmd.environment["WINEDLLOVERRIDES"]?.contains("amd_fidelityfx_dx12=b") == true)
            #expect(cmd.environment["ALLOY_FRAMEGEN"] == nil)
            #expect(cmd.environment["DYLD_INSERT_LIBRARIES"] == nil)
        }

        let m4Backend = WineBackend(hostSilicon: .m4OrNewer)
        let m4Cmd = try m4Backend.launchCommand(for: app, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(m4Cmd.environment["DXMT_ENABLE_METAL4"] == "1")
        #expect(m4Cmd.environment["MULLION_D3D12_METAL4"] == "1")
        #expect(m4Cmd.environment["MULLION_D3D12_RAYTRACING"] == nil)
        #expect(m4Cmd.environment["MULLION_AIRCONV_SKIP"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_RECIPE_CACHE"] == "1")
        #expect(m4Cmd.environment["MULLION_D3D12_SINGLE_INSTANCE"] == nil)
        #expect(m4Cmd.environment["MULLION_M3_MARKER_JOIN"] == nil)
        #expect(m4Cmd.environment["MULLION_M3_TAIL_STAMPS"] == nil)
        #expect(m4Cmd.environment["MULLION_M3_DEPTH_BATCH"] == nil)
        #expect(m4Cmd.environment["MULLION_M3_ARCHIVE_IDLE"] == nil)
        #expect(m4Cmd.environment["MULLION_PIPELINE_REPLAY_THREADS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_PREDECODE_BUFFER_SRVS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_PARALLEL_COMMANDS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_ENCODE_THREADS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_SPARSE_MASK"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_MASK_WEIGHTS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_SIMD_SPHERE_BOUNDS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_UNIFORM_CASES"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_REUSE_TEXEL_ROWS"] == nil)
        #expect(m4Cmd.environment["MULLION_D3D12_INTERVAL_BOUNDS"] == nil)
        #expect(m4Cmd.environment["MULLION_FRAME_PACING"] == nil)
        #expect(m4Cmd.environment["DXMT_TEMP_O2"] == nil)
        #expect(m4Cmd.environment["WINEDLLOVERRIDES"]?.contains("amd_fidelityfx_dx12=b") == true)
        #expect(m4Cmd.environment["ALLOY_FRAMEGEN"] == nil)
        #expect(m4Cmd.environment["DYLD_INSERT_LIBRARIES"] == nil)

        // Alloy FrameGen is OFF by default even if legacy GraphicsSettings had frameGeneration: true
        let legacyGame = WindowsApp(
            name: "Legacy Game",
            kind: .game,
            folder: gameDir,
            executableRelativePath: "Spider-Man.exe",
            prefixID: prefix.id,
            graphics: GraphicsSettings(profile: .maximum, preferMetal4: true, frameGeneration: true)
        )
        let defaultGameCmd = try m4Backend.launchCommand(for: legacyGame, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(defaultGameCmd.environment["ALLOY_FRAMEGEN"] == nil)
        #expect(defaultGameCmd.environment["DYLD_INSERT_LIBRARIES"] == nil)

        // Explicit opt-in enables Alloy FrameGen cleanly
        var optInGame = legacyGame
        optInGame.environment["BLACKWINE_ENABLE_FRAMEGEN"] = "1"
        let optInCmd = try m4Backend.launchCommand(for: optInGame, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(optInCmd.environment["ALLOY_FRAMEGEN"] == "1")
        #expect(optInCmd.environment["DYLD_INSERT_LIBRARIES"] == runtime.alloyFrameGenDylib.path)

        let m1Backend = WineBackend(hostSilicon: .m1)
        let generated = try m1Backend.launchCommand(for: optInGame, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(generated.environment["MULLION_FRAME_PACING"] == nil)
        var lowLatency = app
        lowLatency.environment["MULLION_FRAME_PACING"] = "0"
        let direct = try m1Backend.launchCommand(for: lowLatency, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(direct.environment["MULLION_FRAME_PACING"] == "0")
        var utility = app
        utility.kind = .application
        let nonGame = try m1Backend.launchCommand(for: utility, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(nonGame.environment["MULLION_FRAME_PACING"] == nil)
        let m4NonGame = try m4Backend.launchCommand(for: utility, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(m4NonGame.environment["MULLION_FRAME_PACING"] == nil)
        #expect(m4NonGame.environment["MULLION_D3D12_RECIPE_CACHE"] == nil)

        // Debug opt-out overrides opt-in cleanly
        var debugDisabledGame = optInGame
        debugDisabledGame.environment["BLACKWINE_DISABLE_FRAMEGEN"] = "1"
        let disabledCmd = try m4Backend.launchCommand(for: debugDisabledGame, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(disabledCmd.environment["ALLOY_FRAMEGEN"] == nil)
        #expect(disabledCmd.environment["DYLD_INSERT_LIBRARIES"] == nil)

        var alloyZeroGame = optInGame
        alloyZeroGame.environment["ALLOY_FRAMEGEN"] = "0"
        let zeroCmd = try m4Backend.launchCommand(for: alloyZeroGame, prefix: prefix, runtime: runtime, logLevel: .standard)
        #expect(zeroCmd.environment["DYLD_INSERT_LIBRARIES"] == nil)
    }

    @Test("WineBackend enables D3D12 Mullion hoist/guard flags by default and respects explicit overrides")
    func mullionD3D12HoistAndGuardDefaults() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bw-mullion-flags-\(UUID().uuidString)", isDirectory: true)
        let prefixDir = tmp.appendingPathComponent("prefix", isDirectory: true)
        let gameDir = tmp.appendingPathComponent("game", isDirectory: true)
        let rtRoot = tmp.appendingPathComponent("runtime", isDirectory: true)
        let rtBin = rtRoot.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: prefixDir.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rtBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let wineBin = rtBin.appendingPathComponent("wine")
        try Data("#!/bin/sh\n".utf8).write(to: wineBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineBin.path)
        try Data("WINE REGISTRY Version 2\n".utf8).write(to: prefixDir.appendingPathComponent("system.reg"))

        let targetExe = gameDir.appendingPathComponent("TestGame.exe")
        var pe = Data(repeating: 0, count: 0x200)
        pe[0] = 0x4D; pe[1] = 0x5A
        pe[0x3C] = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45; pe[0x82] = 0x00; pe[0x83] = 0x00
        pe[0x84] = 0x64; pe[0x85] = 0x86
        pe[0x94] = 0xF0; pe[0x95] = 0x00
        pe[0x98] = 0x0B; pe[0x99] = 0x02
        try pe.write(to: targetExe)

        let d3d12Runtime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: wineBin,
            version: "12.0",
            architectures: [.arm64],
            hasDXMT: true,
            hasDXMTD3D12: true,
            hasMetal4: true
        )
        let dx11OnlyRuntime = WineRuntime(
            source: .custom,
            root: rtRoot,
            wineBinary: wineBin,
            version: "12.0",
            architectures: [.arm64],
            hasDXMT: true,
            hasDXMTD3D12: false,
            hasMetal4: false
        )
        let prefix = WinePrefix(name: "Test", path: prefixDir)
        let baseApp = WindowsApp(
            name: "Test Game",
            kind: .game,
            folder: gameDir,
            executableRelativePath: "TestGame.exe",
            prefixID: prefix.id
        )

        // Enabled by default on D3D12 Mullion across Apple Silicon generations and app kinds.
        for gen in [AppleSiliconGeneration.m1, .m3, .m4OrNewer] {
            let backend = WineBackend(hostSilicon: gen)
            let gameCmd = try backend.launchCommand(for: baseApp, prefix: prefix, runtime: d3d12Runtime)
            #expect(gameCmd.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] == "1")
            #expect(gameCmd.environment["MULLION_D3D12_CONVERT_GUARDS"] == "1")

            var utilityApp = baseApp
            utilityApp.kind = .application
            let appCmd = try backend.launchCommand(for: utilityApp, prefix: prefix, runtime: d3d12Runtime)
            #expect(appCmd.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] == "1")
            #expect(appCmd.environment["MULLION_D3D12_CONVERT_GUARDS"] == "1")
        }

        // Not set when the runtime does not provide D3D12 Mullion.
        let m1Backend = WineBackend(hostSilicon: .m1)
        let dx11Cmd = try m1Backend.launchCommand(for: baseApp, prefix: prefix, runtime: dx11OnlyRuntime)
        #expect(dx11Cmd.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] == nil)
        #expect(dx11Cmd.environment["MULLION_D3D12_CONVERT_GUARDS"] == nil)

        // Explicit per-app overrides are respected individually and together.
        var hoistOff = baseApp
        hoistOff.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] = "0"
        let hoistOffCmd = try m1Backend.launchCommand(for: hoistOff, prefix: prefix, runtime: d3d12Runtime)
        #expect(hoistOffCmd.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] == "0")
        #expect(hoistOffCmd.environment["MULLION_D3D12_CONVERT_GUARDS"] == "1")

        var bothOff = baseApp
        bothOff.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] = "0"
        bothOff.environment["MULLION_D3D12_CONVERT_GUARDS"] = "0"
        let bothOffCmd = try WineBackend(hostSilicon: .m4OrNewer).launchCommand(for: bothOff, prefix: prefix, runtime: d3d12Runtime)
        #expect(bothOffCmd.environment["MULLION_D3D12_HOIST_ARRAY_INDEX"] == "0")
        #expect(bothOffCmd.environment["MULLION_D3D12_CONVERT_GUARDS"] == "0")
    }

    @Test("syncCoreRuntimeDLLs refreshes stale FEX and Mullion DLLs in existing prefixes")
    func syncCoreRuntimeDLLsRefreshesStaleFiles() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("bw-sync-dlls-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let rtRoot = tmp.appendingPathComponent("runtime", isDirectory: true)
        let winDir = rtRoot.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
        let pfxRoot = tmp.appendingPathComponent("prefix", isDirectory: true)
        let sys32 = pfxRoot.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try fm.createDirectory(at: winDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: sys32, withIntermediateDirectories: true)

        let newFex = Data("NEW-FEX-BINARY".utf8)
        let newD3d12 = Data("NEW-MULLION-D3D12CORE".utf8)
        try newFex.write(to: winDir.appendingPathComponent("libarm64ecfex.dll"))
        try newD3d12.write(to: winDir.appendingPathComponent("d3d12core.dll"))
        try Data("OLD".utf8).write(to: sys32.appendingPathComponent("libarm64ecfex.dll"))

        let runtime = WineRuntime(
            source: .devHome,
            root: rtRoot,
            wineBinary: rtRoot.appendingPathComponent("bin/wine"),
            architectures: [.arm64]
        )
        let prefix = WinePrefix(name: "test", path: pfxRoot, runtimeID: "test")

        let first = WineBackend.syncCoreRuntimeDLLs(into: prefix, from: runtime)
        #expect(first == 2)
        #expect((try? Data(contentsOf: sys32.appendingPathComponent("libarm64ecfex.dll"))) == newFex)
        #expect((try? Data(contentsOf: sys32.appendingPathComponent("d3d12core.dll"))) == newD3d12)

        // Second pass should be a no-op when size and mtime match
        let second = WineBackend.syncCoreRuntimeDLLs(into: prefix, from: runtime)
        #expect(second == 0)
    }

    @Test("PEIconExtractor shapes square, irregular, and dark transparent icons into macOS squircles")
    func macOSIconSquircleShaping() throws {
        func makeRGBA(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            draw(ctx)
            return try #require(ctx.makeImage())
        }

        func pixelRGBA(_ image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
            let cs = CGColorSpaceCreateDeviceRGB()
            let w = image.width
            let h = image.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let ok = buf.withUnsafeMutableBytes { raw -> Bool in
                guard let ptr = raw.baseAddress,
                      let ctx = CGContext(
                          data: ptr,
                          width: w,
                          height: h,
                          bitsPerComponent: 8,
                          bytesPerRow: w * 4,
                          space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                      ) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            #expect(ok)
            let off = (y * w + x) * 4
            return (buf[off], buf[off + 1], buf[off + 2], buf[off + 3])
        }

        let outSize = 256
        let insetPx = Int(Double(outSize) * 0.095)

        // 1. Full-bleed opaque red square (e.g. Spider-Man style)
        let redSquare = try makeRGBA(width: 256, height: 256) { ctx in
            ctx.setFillColor(CGColor(red: 0.78, green: 0.08, blue: 0.08, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        }
        let roundedRed = PEIconExtractor.renderMacOSAppIcon(redSquare, size: outSize)
        #expect(try pixelRGBA(roundedRed, x: 2, y: 2).a == 0)
        #expect(try pixelRGBA(roundedRed, x: insetPx + 2, y: insetPx + 2).a == 0)
        let redMidEdge = try pixelRGBA(roundedRed, x: outSize / 2, y: insetPx + 8)
        #expect(redMidEdge.a == 255)
        #expect(redMidEdge.r > 150)

        // 2. Wide irregular bright cyan bar with transparent margins
        let wideShape = try makeRGBA(width: 256, height: 256) { ctx in
            ctx.setFillColor(CGColor(red: 0.2, green: 0.85, blue: 0.95, alpha: 1.0))
            ctx.fill(CGRect(x: 20, y: 96, width: 216, height: 64))
        }
        let roundedWide = PEIconExtractor.renderMacOSAppIcon(wideShape, size: outSize)
        #expect(try pixelRGBA(roundedWide, x: 2, y: 2).a == 0)
        #expect(try pixelRGBA(roundedWide, x: insetPx + 2, y: insetPx + 2).a == 0)
        // Adaptive dark squircle plate fills mid-edge outside the bar
        let plateTop = try pixelRGBA(roundedWide, x: outSize / 2, y: insetPx + 10)
        #expect(plateTop.a == 255)
        #expect(plateTop.r < 80)
        // Center preserves bright cyan bar
        let centerCyan = try pixelRGBA(roundedWide, x: outSize / 2, y: outSize / 2)
        #expect(centerCyan.b > 200)

        // 3. Dark black circle on transparent background -> gets light pearl squircle plate
        let darkCircle = try makeRGBA(width: 256, height: 256) { ctx in
            ctx.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1.0))
            ctx.fillEllipse(in: CGRect(x: 24, y: 24, width: 208, height: 208))
        }
        let roundedDark = PEIconExtractor.renderMacOSAppIcon(darkCircle, size: outSize)
        let lightPlate = try pixelRGBA(roundedDark, x: outSize / 2, y: insetPx + 10)
        #expect(lightPlate.a == 255)
        #expect(lightPlate.r > 200 && lightPlate.g > 200 && lightPlate.b > 200)
    }

    @Test("MacAppShortcutGenerator upgrades legacy shell stubs to host binary and sets host dock env")
    func hostBundleUpgradeAndEnv() throws {
        let fm = FileManager.default
        let exe = home.appendingPathComponent(".blackwine/targets/7zip/x/x64/7zFM.exe")
        guard fm.fileExists(atPath: exe.path) else { return }

        let tmp = fm.temporaryDirectory.appendingPathComponent("bw-host-upgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)

        let fakeHost = tmp.appendingPathComponent("blackwine-host")
        // Minimal Mach-O header magic so it is not detected as a `#!` shell stub
        var fakeBinary = Data([0xCF, 0xFA, 0xED, 0xFE])
        fakeBinary.append(Data(repeating: 0, count: 64))
        try fakeBinary.write(to: fakeHost)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: fakeHost.path)

        let app = WindowsApp(
            name: "7-Zip Test",
            kind: .application,
            folder: exe.deletingLastPathComponent(),
            executableRelativePath: exe.lastPathComponent
        )
        let shortcutsDir = tmp.appendingPathComponent("Apps", isDirectory: true)
        let iconCache = tmp.appendingPathComponent("Icons", isDirectory: true)

        // Generate legacy shell-stub bundle first (without hostExecutablePath)
        let legacy = try MacAppShortcutGenerator.generate(
            for: app,
            in: shortcutsDir,
            iconCacheDirectory: iconCache,
            blackwineExecutablePath: "/bin/echo",
            hostExecutablePath: "/nonexistent/blackwine-host"
        )
        #expect(MacAppShortcutGenerator.hostLaunchExecutable(for: legacy.appBundleURL) == nil)

        var appWithShortcut = app
        appWithShortcut.shortcutAppPath = legacy.appBundleURL

        let upgraded = try #require(MacAppShortcutGenerator.ensureHostBundle(
            for: appWithShortcut,
            cacheDirectory: tmp.appendingPathComponent("CacheApps", isDirectory: true),
            iconCacheDirectory: iconCache,
            hostExecutablePath: fakeHost.path
        ))
        let hostExec = try #require(MacAppShortcutGenerator.hostLaunchExecutable(for: upgraded.appBundleURL))
        #expect(fm.isExecutableFile(atPath: hostExec.path))
        let plistData = try Data(contentsOf: upgraded.appBundleURL.appendingPathComponent("Contents/Info.plist"))
        let plist = try #require(PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any])
        #expect(plist["LSMultipleInstancesProhibited"] as? Bool == true)
        #expect(plist["BlackwineAppID"] as? String == app.id.uuidString)
    }
}
