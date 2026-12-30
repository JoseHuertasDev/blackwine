// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum LogRedactor {
    public static let homePath: String = FileManager.default.homeDirectoryForCurrentUser.path

    private static let sensitiveEnvFragments: [String] = [
        "TOKEN", "SECRET", "PASSWORD", "PASSWD", "API_KEY", "APIKEY",
        "PRIVATE_KEY", "ACCESS_KEY", "AUTH", "COOKIE", "BEARER",
        "CREDENTIAL", "SESSION_ID", "SESSION_KEY", "JWT",
    ]

    public static func isSensitiveEnvironmentKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        if upper.hasPrefix("BLACKWINE_") || upper.hasPrefix("MULLION_") || upper.hasPrefix("DXMT_")
            || upper.hasPrefix("FEX_") || upper.hasPrefix("WINE") || upper.hasPrefix("MTL_")
            || upper.hasPrefix("ALLOY_") {
            return false
        }
        return sensitiveEnvFragments.contains { upper.contains($0) }
    }

    static func redactEnvironment(_ values: [String: String], clean: (String) -> String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: values.map { key, value in
            if isSensitiveEnvironmentKey(key) { return (key, "<redacted>") }
            let prefix = "\(key)="
            let combined = clean(prefix + value)
            return (key, combined.hasPrefix(prefix) ? String(combined.dropFirst(prefix.count)) : clean(value))
        })
    }

    static func redactArguments(_ arguments: [String], clean: (String) -> String) -> [String] {
        var hideNext = false
        return arguments.map { argument in
            if hideNext {
                hideNext = false
                return "<redacted>"
            }
            if argument.hasPrefix("-") {
                let key = argument.prefix { $0 != "=" && $0 != ":" }
                if isSensitiveEnvironmentKey(key.replacingOccurrences(of: "-", with: "_")) {
                    hideNext = key.count == argument.count
                    return hideNext ? argument : String(argument.prefix(key.count + 1)) + "<redacted>"
                }
            }
            return clean(argument)
        }
    }

    public static func redact(
        _ text: String,
        homePath: String = LogRedactor.homePath,
        username: String = NSUserName()
    ) -> String {
        guard !text.isEmpty else { return text }
        var output = text

        let cleanHome = trimTrailingSlashes(homePath)
        if !cleanHome.isEmpty {
            output = output.replacingOccurrences(of: cleanHome, with: "~")
        }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanUser.isEmpty {
            let escapedUser = NSRegularExpression.escapedPattern(for: cleanUser)
            output = replaceRegex(
                #"(?i)users[/\\]"# + escapedUser + #"(?=$|[/\\:\s"'<>|,;)}\]])"#,
                in: output,
                with: "users/<user>"
            )
        }

        output = replaceRegex(
            #"(?i)\bBearer\s+[A-Za-z0-9\-._~+/]+=*"#,
            in: output,
            with: "Bearer <redacted>"
        )

        output = replaceRegex(
            #"(?i)(\b[A-Za-z0-9_]*(?:access_token|refresh_token|id_token|client_secret|api_key|apikey|auth_code|session_id|session_key|private_key|password|passwd|secret|token|credential|cookie|pwd)\b"?\s*[:=]\s*)(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s"'&,;)}\]]+)"#,
            in: output,
            with: "$1<redacted>"
        )

        output = replaceRegex(
            #"\b7656119\d{10}\b"#,
            in: output,
            with: "<steamid>"
        )

        output = replaceRegex(
            #"\b(?!(?:127\.0\.0\.1|0\.0\.0\.0)\b)\d{1,3}(?:\.\d{1,3}){3}\b"#,
            in: output,
            with: "<ip>"
        )

        return output
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func replaceRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
