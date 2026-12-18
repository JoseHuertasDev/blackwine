// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum SupportPlatform: String, CaseIterable, Equatable, Sendable {
    case cafecito
    case githubSponsors

    public var url: URL {
        switch self {
        case .cafecito:
            return SupportLinks.cafecitoURL
        case .githubSponsors:
            return SupportLinks.githubSponsorsURL
        }
    }

    public var systemImage: String {
        switch self {
        case .cafecito:
            return "cup.and.saucer.fill"
        case .githubSponsors:
            return "heart.fill"
        }
    }

    public func primaryLabel(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .cafecito:
            return L10n.t(en: "Buy me a Cafecito", es: "Invitame un cafecito", language: language)
        case .githubSponsors:
            return L10n.t(en: "Sponsor on GitHub", es: "Apoyar en GitHub", language: language)
        }
    }

    public func shortLabel(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .cafecito:
            return "Cafecito"
        case .githubSponsors:
            return "GitHub Sponsors"
        }
    }

    public func menuLabel(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .cafecito:
            return L10n.t(en: "Buy me a Cafecito…", es: "Invitame un cafecito…", language: language)
        case .githubSponsors:
            return L10n.t(en: "Sponsor on GitHub…", es: "Apoyar en GitHub Sponsors…", language: language)
        }
    }

    public func sidebarSubtitle(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .cafecito:
            return L10n.t(en: "Support BlackWine", es: "Apoyá BlackWine", language: language)
        case .githubSponsors:
            return "GitHub Sponsors"
        }
    }

    public func inviteCopy(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .cafecito:
            return L10n.t(
                en: "BlackWine is free and open source. If it works for you, a Cafecito helps keep it going.",
                es: "BlackWine es gratis y open source. Si te sirve, un cafecito ayuda a sostenerlo.",
                language: language
            )
        case .githubSponsors:
            return L10n.t(
                en: "BlackWine is free and open source. If it works for you, sponsoring on GitHub helps keep it going.",
                es: "BlackWine es gratis y open source. Si te sirve, podés apoyarlo en GitHub Sponsors.",
                language: language
            )
        }
    }
}

public enum SupportLinks {
    public static let cafecitoURL = URL(string: "https://cafecito.app/jhuertasdev")!
    public static let defaultGitHubSponsorsURL = URL(string: "https://github.com/sponsors/JoseHuertasDev")!
    public static let githubRepoURL = URL(string: "https://github.com/JoseHuertasDev/blackwine")!

    public static var githubSponsorsURL: URL {
        sponsorsURL(from: Bundle.main.object(forInfoDictionaryKey: "BlackWineSponsorsURL") as? String)
            ?? defaultGitHubSponsorsURL
    }

    public static func sponsorsURL(from rawValue: String?) -> URL? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func isArgentinaRegion(locale: Locale = .autoupdatingCurrent) -> Bool {
        locale.region?.identifier.uppercased() == "AR"
    }

    public static func preferredPlatform(locale: Locale = .autoupdatingCurrent) -> SupportPlatform {
        isArgentinaRegion(locale: locale) ? .cafecito : .githubSponsors
    }

    public static func secondaryPlatform(locale: Locale = .autoupdatingCurrent) -> SupportPlatform {
        preferredPlatform(locale: locale) == .cafecito ? .githubSponsors : .cafecito
    }
}

public enum TermsOfUse {
    public static let currentVersion = 1

    public static var updatedDate: String {
        localizedUpdatedDate()
    }

    public static func localizedUpdatedDate(language: ResolvedLanguage? = nil) -> String {
        L10n.t(en: "December 17, 2026", es: "17 de diciembre de 2026", language: language)
    }

    public static var title: String {
        localizedTitle()
    }

    public static func localizedTitle(language: ResolvedLanguage? = nil) -> String {
        L10n.t(
            en: "Terms of Use & Anonymous Diagnostics",
            es: "Términos de uso y diagnóstico anónimo",
            language: language
        )
    }

    public static var intro: String {
        localizedIntro()
    }

    public static func localizedIntro(language: ResolvedLanguage? = nil) -> String {
        L10n.t(
            en: "BlackWine runs Windows apps and games natively on Apple Silicon Macs. Read what it does and what anonymous data official builds send before continuing.",
            es: "BlackWine corre apps y juegos de Windows de forma nativa en Macs con Apple Silicon. Leé cómo funciona y qué datos anónimos mandan las versiones oficiales antes de seguir.",
            language: language
        )
    }

    public struct Section: Identifiable, Hashable, Sendable {
        public let id: String
        public let symbol: String
        public let title: String
        public let paragraphs: [String]

        public init(id: String, symbol: String, title: String, paragraphs: [String]) {
            self.id = id
            self.symbol = symbol
            self.title = title
            self.paragraphs = paragraphs
        }
    }

    public static var sections: [Section] {
        localizedSections()
    }

    public static func localizedSections(language: ResolvedLanguage? = nil) -> [Section] {
        [
            Section(
                id: "free-software",
                symbol: "heart.circle.fill",
                title: L10n.t(en: "Free & Open-Source Software", es: "Software libre y gratuito", language: language),
                paragraphs: [
                    L10n.t(
                        en: "Licensed under GNU GPL-3.0-or-later. Free, with no subscriptions or paid tiers.",
                        es: "Licencia GNU GPL-3.0-or-later. Gratis, sin suscripciones ni funciones pagas.",
                        language: language
                    ),
                    L10n.t(
                        en: "Support is optional via GitHub Sponsors (github.com/sponsors/JoseHuertasDev) or Cafecito (cafecito.app/jhuertasdev, Argentina).",
                        es: "Si querés colaborar, podés hacerlo en Cafecito (cafecito.app/jhuertasdev, Argentina) o en GitHub Sponsors (github.com/sponsors/JoseHuertasDev).",
                        language: language
                    ),
                ]
            ),
            Section(
                id: "anonymous-telemetry",
                symbol: "chart.bar.doc.horizontal",
                title: L10n.t(
                    en: "Mandatory Anonymous Technical Telemetry",
                    es: "Telemetría técnica anónima obligatoria",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "When an app closes or crashes, official builds send an anonymous report so we can catch regressions and fix broken games by Mac model.",
                        es: "Al cerrar una app o si crashea, las versiones oficiales mandan un reporte técnico anónimo para detectar regresiones y arreglar juegos según cada Mac.",
                        language: language
                    ),
                    L10n.t(
                        en: "Sent: Apple Silicon chip, RAM, macOS version, display Hz, app name, PE architecture, session length, average FPS, 1% low, P95 frame time, stutters, shader compiles, thermal/power state, build commits, and on errors a crash hash plus a redacted log tail.",
                        es: "Qué se manda: chip Apple Silicon, RAM, versión de macOS, Hz de pantalla, nombre del juego o app, arquitectura PE, duración, FPS promedio, 1 % low, frame time P95, stutters, shaders compilados, estado térmico/energía, commits del build y, si hubo error, un hash del fallo y la cola del log sin datos personales.",
                        language: language
                    ),
                    L10n.t(
                        en: "What is NEVER collected: personal files, documents, game saves, passwords, tokens, macOS or Windows usernames, SteamIDs, or IP addresses.",
                        es: "Qué NUNCA se recopila: archivos personales, documentos, partidas guardadas, contraseñas, tokens, usuarios de macOS o Windows, SteamID ni direcciones IP.",
                        language: language
                    ),
                ]
            ),
            Section(
                id: "no-affiliation",
                symbol: "building.2",
                title: L10n.t(en: "No Third-Party Affiliation", es: "Sin afiliación con terceros", language: language),
                paragraphs: [
                    L10n.t(
                        en: "BlackWine is independent and not affiliated with Apple, Microsoft, Valve, CodeWeavers, or any game publisher.",
                        es: "BlackWine es independiente y no tiene relación con Apple, Microsoft, Valve, CodeWeavers ni con los editores de los juegos.",
                        language: language
                    ),
                    L10n.t(
                        en: "Only run Windows games and apps you own.",
                        es: "Usá solo juegos y programas con licencia propia.",
                        language: language
                    ),
                ]
            ),
            Section(
                id: "warranty-limits",
                symbol: "exclamationmark.shield",
                title: L10n.t(en: "Limitations & Warranty Disclaimer", es: "Límites y ausencia de garantía", language: language),
                paragraphs: [
                    L10n.t(
                        en: "Provided AS IS, with no guarantee that every title will work.",
                        es: "Se entrega tal cual (AS IS), sin garantía de que todos los juegos funcionen.",
                        language: language
                    ),
                    L10n.t(
                        en: "Games that require Windows kernel anti-cheat (EasyAntiCheat, BattlEye, Vanguard) do not work on macOS.",
                        es: "Los juegos con anti-cheat de kernel en Windows (EasyAntiCheat, BattlEye, Vanguard) no andan en macOS.",
                        language: language
                    ),
                ]
            ),
        ]
    }
}

public enum GraphicsGuide {
    public struct Step: Identifiable, Hashable, Sendable {
        public let id: String
        public let symbol: String
        public let title: String
        public let paragraphs: [String]

        public init(id: String, symbol: String, title: String, paragraphs: [String]) {
            self.id = id
            self.symbol = symbol
            self.title = title
            self.paragraphs = paragraphs
        }
    }

    public static func steps(
        displayRefreshRate: Int,
        language: ResolvedLanguage? = nil
    ) -> [Step] {
        let hz = max(displayRefreshRate, 60)
        let frameGenTip: String
        if hz >= 120 {
            frameGenTip = L10n.t(
                en: "Your display runs at \(hz) Hz. If a game already hits 60 FPS, Frame Generation can push it toward \(hz) FPS. Turn it off per game if you notice input lag or HUD glitches.",
                es: "Tu pantalla va a \(hz) Hz. Si un juego ya tira 60 FPS, Frame Generation puede acercarlo a \(hz) Hz. Apagalo en ese juego si ves lag o glitches en el HUD.",
                language: language
            )
        } else {
            frameGenTip = L10n.t(
                en: "Your display runs at \(hz) Hz. If a game sits below 45 FPS, try Frame Generation or cap it at 30 or 60 FPS for even pacing.",
                es: "Tu pantalla va a \(hz) Hz. Si el juego queda abajo de 45 FPS, probá Frame Generation o clavalo en 30 o 60 FPS.",
                language: language
            )
        }

        return [
            Step(
                id: "profile",
                symbol: "gauge.with.dots.needle.67percent",
                title: L10n.t(
                    en: "1. Performance profile",
                    es: "1. Elegí el perfil según tu Mac",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "Use Maximum on actively cooled Macs (MacBook Pro, Mac Studio, Mac mini). Use Balanced on MacBook Air or longer sessions to avoid thermal throttling.",
                        es: "Usá Máximo en Macs con ventilador (MacBook Pro, Mac Studio, Mac mini). Elegí Balanceado en MacBook Air o sesiones largas para no ahogarla por calor.",
                        language: language
                    ),
                ]
            ),
            Step(
                id: "power-gamemode",
                symbol: "bolt.fill",
                title: L10n.t(
                    en: "2. Plug in & turn off Low Power Mode",
                    es: "2. Enchufala y sacá Bajo Consumo",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "Play on AC power with Low Power Mode off. BlackWine triggers macOS Game Mode when games start.",
                        es: "Jugá enchufado y con el Modo de bajo consumo apagado. Al abrir un juego, macOS activa el Modo Juego.",
                        language: language
                    ),
                ]
            ),
            Step(
                id: "heavy-settings",
                symbol: "slider.horizontal.3",
                title: L10n.t(
                    en: "3. Dial down the heavy graphics toggles",
                    es: "3. Bajá lo que más mata la GPU",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "Ultra shadows, Ray Tracing, volumetric fog, and ambient occlusion cost the most GPU time. Dropping them to Medium or High often doubles FPS.",
                        es: "Sombras en Ultra, Ray Tracing, niebla volumétrica y oclusión ambiental se comen la GPU. Bajarlos a Medio o Alto suele duplicar los FPS.",
                        language: language
                    ),
                ]
            ),
            Step(
                id: "resolution-metalfx",
                symbol: "aspectratio",
                title: L10n.t(
                    en: "4. Pick 1080p/1440p + MetalFX",
                    es: "4. Jugá en 1080p/1440p + MetalFX",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "Skip native 4K on Retina screens: 1080p or 1440p looks sharp. Turn on FSR in-game (mapped to MetalFX Temporal) or spatial MetalFX in the game's BlackWine settings.",
                        es: "Evitá 4K nativo en pantallas Retina: 1080p o 1440p se ven nítidos. Activá FSR adentro del juego (se traduce a MetalFX Temporal) o MetalFX en las opciones del juego.",
                        language: language
                    ),
                ]
            ),
            Step(
                id: "framegen-refresh",
                symbol: "rectangle.stack.badge.play",
                title: L10n.t(
                    en: "5. Frame Generation & refresh rate",
                    es: "5. Frame Generation y Hz de pantalla",
                    language: language
                ),
                paragraphs: [frameGenTip]
            ),
            Step(
                id: "thermals-ram",
                symbol: "thermometer.medium",
                title: L10n.t(
                    en: "6. RAM pressure & first-run shaders",
                    es: "6. Memoria RAM y primeros minutos",
                    language: language
                ),
                paragraphs: [
                    L10n.t(
                        en: "With 16 GB RAM or less, close heavy browsers first and skip Ultra/4K texture packs. The first few minutes of a new game may stutter while shaders compile.",
                        es: "Con 16 GB o menos, cerrá navegadores antes de jugar y evitá texturas Ultra/4K. Es normal algún tirón los primeros minutos mientras compila shaders.",
                        language: language
                    ),
                ]
            ),
        ]
    }
}
