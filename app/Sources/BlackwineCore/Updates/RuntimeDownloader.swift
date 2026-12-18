// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

public enum UpdateError: Error, LocalizedError, Equatable, Sendable {
    case untrustedURL(String)
    case invalidResponse(String)
    case httpError(Int)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case invalidPackage(String)
    case incompatibleMacOS(required: String)
    case fileSystemError(String)

    public var errorDescription: String? {
        switch self {
        case .untrustedURL(let raw):
            return L10n.t(
                en: "Untrusted update URL (HTTPS required): \(raw)",
                es: "URL de actualización no confiable (requiere HTTPS): \(raw)"
            )
        case .invalidResponse(let detail):
            return L10n.t(
                en: "Invalid server response: \(detail)",
                es: "Respuesta inválida del servidor: \(detail)"
            )
        case .httpError(let code):
            return L10n.t(
                en: "Download failed with HTTP status \(code).",
                es: "La descarga falló con código HTTP \(code)."
            )
        case .checksumMismatch(let expected, let actual):
            return L10n.t(
                en: "SHA-256 verification failed (expected \(expected.prefix(12))…, got \(actual.prefix(12))…).",
                es: "Falló la verificación SHA-256 (esperado \(expected.prefix(12))…, recibido \(actual.prefix(12))…)."
            )
        case .extractionFailed(let detail):
            return L10n.t(
                en: "Could not extract package: \(detail)",
                es: "No se pudo extraer el paquete: \(detail)"
            )
        case .invalidPackage(let detail):
            return L10n.t(
                en: "Invalid package structure: \(detail)",
                es: "Estructura de paquete inválida: \(detail)"
            )
        case .incompatibleMacOS(let required):
            return L10n.t(
                en: "This update requires macOS \(required) or later.",
                es: "Esta actualización requiere macOS \(required) o superior."
            )
        case .fileSystemError(let detail):
            return L10n.t(
                en: "File system error: \(detail)",
                es: "Error de sistema de archivos: \(detail)"
            )
        }
    }
}

public struct RuntimePackageEntry: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var name: String
    public var url: URL
    public var sha256: String
    public var downloadBytes: Int64
    public var installedBytes: Int64
    public var minimumMacOS: String
    public var wineCommit: String
    public var fexCommit: String
    public var mullionCommit: String

    public init(
        id: String,
        version: String,
        name: String,
        url: URL,
        sha256: String,
        downloadBytes: Int64,
        installedBytes: Int64,
        minimumMacOS: String = "27.0",
        wineCommit: String,
        fexCommit: String,
        mullionCommit: String
    ) {
        self.id = id
        self.version = version
        self.name = name
        self.url = url
        self.sha256 = sha256
        self.downloadBytes = downloadBytes
        self.installedBytes = installedBytes
        self.minimumMacOS = minimumMacOS
        self.wineCommit = wineCommit
        self.fexCommit = fexCommit
        self.mullionCommit = mullionCommit
    }
}

public struct RuntimeManifest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var runtimes: [RuntimePackageEntry]

    public init(schemaVersion: Int = 1, runtimes: [RuntimePackageEntry]) {
        self.schemaVersion = schemaVersion
        self.runtimes = runtimes
    }
}

public enum RuntimeDownloader {
    public static func configuredComponentsURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> URL? {
        let raw = environment["BLACKWINE_COMPONENTS_URL"] ?? (infoDictionary?["BlackWineComponentsURL"] as? String)
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), isTrustedURL(url) else {
            return nil
        }
        return url
    }

    public static func isTrustedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
        }
        return false
    }

    public static func sha256(of fileURL: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }
        defer { try? handle.close() }

        var hasher = CryptoKit.SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw UpdateError.fileSystemError(error.localizedDescription)
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func fetchManifest(from url: URL) async throws -> RuntimeManifest {
        guard isTrustedURL(url) else {
            throw UpdateError.untrustedURL(url.absoluteString)
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpError(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(RuntimeManifest.self, from: data)
        } catch {
            throw UpdateError.invalidResponse(error.localizedDescription)
        }
    }

    public static func install(
        _ package: RuntimePackageEntry,
        into runtimeDir: URL,
        downloadsDir: URL,
        hostVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        progress: (@Sendable (Double?, String) -> Void)? = nil
    ) async throws -> RuntimePackageEntry {
        guard isTrustedURL(package.url) else {
            throw UpdateError.untrustedURL(package.url.absoluteString)
        }
        if !package.minimumMacOS.isEmpty && !isHostMacOSAtLeast(package.minimumMacOS, hostVersion: hostVersion) {
            throw UpdateError.incompatibleMacOS(required: package.minimumMacOS)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }

        progress?(
            0.0,
            L10n.t(
                en: "Downloading BlackWine engine \(package.version)…",
                es: "Descargando motor BlackWine \(package.version)…"
            )
        )

        let archiveURL = downloadsDir.appendingPathComponent("\(sanitizedComponent(package.id))-\(sanitizedComponent(package.version)).tar.xz")
        try? fm.removeItem(at: archiveURL)

        let (tempDownloadURL, response) = try await downloadWithProgress(from: package.url) { fraction in
            let scaled = fraction.map { min(0.75, max(0.0, $0 * 0.75)) }
            progress?(
                scaled,
                L10n.t(
                    en: "Downloading BlackWine engine \(package.version)…",
                    es: "Descargando motor BlackWine \(package.version)…"
                )
            )
        }

        guard let http = response as? HTTPURLResponse else {
            try? fm.removeItem(at: tempDownloadURL)
            throw UpdateError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            try? fm.removeItem(at: tempDownloadURL)
            throw UpdateError.httpError(http.statusCode)
        }

        do {
            try fm.moveItem(at: tempDownloadURL, to: archiveURL)
        } catch {
            try? fm.removeItem(at: tempDownloadURL)
            throw UpdateError.fileSystemError(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: archiveURL) }

        progress?(
            0.78,
            L10n.t(en: "Verifying SHA-256 checksum…", es: "Verificando integridad SHA-256…")
        )
        let actualHash = try sha256(of: archiveURL)
        let expectedHash = package.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualHash.lowercased() == expectedHash else {
            throw UpdateError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        progress?(
            0.85,
            L10n.t(en: "Extracting engine archive…", es: "Extrayendo motor…")
        )

        let parentDir = runtimeDir.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }

        let stagingDir = parentDir.appendingPathComponent(".\(runtimeDir.lastPathComponent).staging.\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }
        defer { try? fm.removeItem(at: stagingDir) }

        try runProcess(
            executable: "/usr/bin/tar",
            arguments: ["-xJf", archiveURL.path, "-C", stagingDir.path]
        ) { errText in
            UpdateError.extractionFailed(errText)
        }

        guard let extractedRoot = locateRuntimeRoot(in: stagingDir, fileManager: fm) else {
            throw UpdateError.invalidPackage(
                L10n.t(
                    en: "Archive does not contain wine.app/Contents/MacOS/wine or bin/wine.",
                    es: "El paquete no contiene wine.app/Contents/MacOS/wine ni bin/wine."
                )
            )
        }

        progress?(
            0.95,
            L10n.t(en: "Installing engine…", es: "Instalando motor…")
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let markerData = try encoder.encode(package)
        let markerURL = extractedRoot.appendingPathComponent(".installed-package.json")
        do {
            try markerData.write(to: markerURL, options: .atomic)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }

        try swapAtomically(newRoot: extractedRoot, destination: runtimeDir, parentDir: parentDir, fileManager: fm)

        progress?(
            1.0,
            L10n.t(en: "Engine installed", es: "Motor instalado")
        )
        return package
    }

    static func isHostMacOSAtLeast(
        _ minimumVersion: String,
        hostVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> Bool {
        let parts = minimumVersion
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".")
            .compactMap { Int($0) }
        guard !parts.isEmpty else { return true }
        let reqMajor = parts[0]
        let reqMinor = parts.count > 1 ? parts[1] : 0
        let reqPatch = parts.count > 2 ? parts[2] : 0

        if hostVersion.majorVersion != reqMajor {
            return hostVersion.majorVersion > reqMajor
        }
        if hostVersion.minorVersion != reqMinor {
            return hostVersion.minorVersion > reqMinor
        }
        return hostVersion.patchVersion >= reqPatch
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        makeError: (String) -> UpdateError
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw makeError(error.localizedDescription)
        }
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(decoding: errData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw makeError(errText.isEmpty ? "Exit code \(process.terminationStatus)" : errText)
        }
    }

    private static func locateRuntimeRoot(in stagingDir: URL, fileManager: FileManager) -> URL? {
        if hasWineExecutable(in: stagingDir, fileManager: fileManager) {
            return stagingDir
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: stagingDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let dirs = children.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if dirs.count == 1, hasWineExecutable(in: dirs[0], fileManager: fileManager) {
            return dirs[0]
        }
        for dir in dirs where hasWineExecutable(in: dir, fileManager: fileManager) {
            return dir
        }
        return nil
    }

    private static func hasWineExecutable(in root: URL, fileManager: FileManager) -> Bool {
        let appLoader = root.appendingPathComponent("wine.app/Contents/MacOS/wine").path
        let binLoader = root.appendingPathComponent("bin/wine").path
        return fileManager.isExecutableFile(atPath: appLoader) || fileManager.isExecutableFile(atPath: binLoader)
    }

    private static func swapAtomically(
        newRoot: URL,
        destination: URL,
        parentDir: URL,
        fileManager: FileManager
    ) throws {
        let backup = parentDir.appendingPathComponent(".\(destination.lastPathComponent).backup.\(UUID().uuidString)", isDirectory: true)
        let hadExisting = fileManager.fileExists(atPath: destination.path)
        do {
            if hadExisting {
                try fileManager.moveItem(at: destination, to: backup)
            }
            do {
                try fileManager.moveItem(at: newRoot, to: destination)
            } catch {
                if hadExisting, fileManager.fileExists(atPath: backup.path) {
                    try? fileManager.moveItem(at: backup, to: destination)
                }
                throw error
            }
            if hadExisting {
                try? fileManager.removeItem(at: backup)
            }
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }
    }

    private static func sanitizedComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(scalars)
        return cleaned.isEmpty ? "runtime" : cleaned
    }

    private static func downloadWithProgress(
        from url: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = DownloadDelegate(onProgress: onProgress, continuation: continuation)
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: url)
            delegate.attach(session: session)
            task.resume()
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let onProgress: @Sendable (Double?) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession?
    private var downloadedTempURL: URL?

    init(
        onProgress: @escaping @Sendable (Double?) -> Void,
        continuation: CheckedContinuation<(URL, URLResponse), Error>
    ) {
        self.onProgress = onProgress
        self.continuation = continuation
    }

    func attach(session: URLSession) {
        lock.withLock { self.session = session }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        _ = bytesWritten
        if totalBytesExpectedToWrite > 0 {
            onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        } else {
            onProgress(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Copy out before URLSession removes `location` upon return from this delegate callback.
        let safeCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-dl-\(UUID().uuidString).tmp")
        do {
            try FileManager.default.copyItem(at: location, to: safeCopy)
            lock.withLock { downloadedTempURL = safeCopy }
        } catch {
            complete(with: .failure(UpdateError.fileSystemError(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if let temp = lock.withLock({ downloadedTempURL }) {
                try? FileManager.default.removeItem(at: temp)
            }
            complete(with: .failure(error))
            return
        }
        guard let temp = lock.withLock({ downloadedTempURL }), let response = task.response else {
            complete(with: .failure(UpdateError.invalidResponse("Missing downloaded payload or response")))
            return
        }
        complete(with: .success((temp, response)))
    }

    private func complete(with result: Result<(URL, URLResponse), Error>) {
        let (cont, activeSession): (CheckedContinuation<(URL, URLResponse), Error>?, URLSession?) = lock.withLock {
            let c = continuation
            let s = session
            continuation = nil
            session = nil
            return (c, s)
        }
        activeSession?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }
}
