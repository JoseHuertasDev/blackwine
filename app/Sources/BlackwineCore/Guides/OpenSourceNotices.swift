// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct NoticeComponent: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let license: String
    public let role: String
    public let url: URL

    public init(id: String, name: String, license: String, role: String, url: URL) {
        self.id = id
        self.name = name
        self.license = license
        self.role = role
        self.url = url
    }
}

public struct NoticeGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let note: String
    public let components: [NoticeComponent]

    public init(id: String, title: String, note: String, components: [NoticeComponent]) {
        self.id = id
        self.title = title
        self.note = note
        self.components = components
    }
}

public enum OpenSourceNotices {
    public static var intro: String {
        localizedIntro()
    }

    public static func localizedIntro(language: ResolvedLanguage? = nil) -> String {
        L10n.t(
            en: """
            BlackWine builds on upstream open-source projects (Wine, FEX, DXMT, Mullion, and Alloy) under GPL, LGPL, MIT, and zlib licenses. We integrate them, send patches upstream, and publish all fork source code.
            """,
            es: """
            BlackWine se apoya en proyectos libres existentes (Wine, FEX, DXMT, Mullion y Alloy) bajo licencias GPL, LGPL, MIT y zlib. Integramos su código, enviamos parches aguas arriba y publicamos nuestros forks.
            """,
            language: language
        )
    }

    public static var groups: [NoticeGroup] {
        localizedGroups()
    }

    public static func localizedGroups(language: ResolvedLanguage? = nil) -> [NoticeGroup] {
        [
            NoticeGroup(
                id: "blackwine",
                title: "BlackWine",
                note: L10n.t(
                    en: "Native Swift 6 app for Apple Silicon, launcher, prefix manager, and packaging.",
                    es: "Aplicación nativa Swift 6 para Apple Silicon, lanzador, gestor de entornos y empaquetado.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "blackwine-app",
                        name: "BlackWine (JoseHuertasDev/blackwine)",
                        license: "GNU GPL-3.0-or-later",
                        role: L10n.t(
                            en: "Main application, CLI, and native macOS integration engine.",
                            es: "Aplicación principal, CLI y motor de integración nativo en macOS.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/JoseHuertasDev/blackwine")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "wine",
                title: L10n.t(en: "WineHQ & MetalSharp-Wine", es: "WineHQ y MetalSharp-Wine", language: language),
                note: L10n.t(
                    en: "Native ARM64 Win32/Win64 compatibility layer with WoW64 and ARM64EC support.",
                    es: "Capa de compatibilidad Win32/Win64 ARM64 nativa con soporte WoW64 y ARM64EC.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "winehq",
                        name: "WineHQ",
                        license: "GNU LGPL-2.1-or-later",
                        role: L10n.t(
                            en: "Base Windows API implementation and executable loader.",
                            es: "Implementación base de APIs de Windows y cargador de ejecutables.",
                            language: language
                        ),
                        url: URL(string: "https://www.winehq.org")!
                    ),
                    NoticeComponent(
                        id: "metalsharp-wine",
                        name: "metalsharp/MetalSharp-Wine",
                        license: "GNU LGPL-2.1-or-later",
                        role: L10n.t(
                            en: "Wine ARM64 integration with FEX and Metal on Apple Silicon.",
                            es: "Integración de Wine ARM64 con FEX y Metal en Apple Silicon.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/metalsharp/MetalSharp-Wine")!
                    ),
                    NoticeComponent(
                        id: "blackwine-wine-fork",
                        name: "Fork JoseHuertasDev/MetalSharp-Wine",
                        license: "GNU LGPL-2.1-or-later",
                        role: L10n.t(
                            en: "blackwine/wine branch with bundled loader support for Apple Developer ID.",
                            es: "Rama blackwine/wine con loader empaquetado para Apple Developer ID.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/JoseHuertasDev/MetalSharp-Wine")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "fex",
                title: "FEX-Emu",
                note: L10n.t(
                    en: "JIT translation and AOT caching from x86/x86-64 instructions to native ARM64 without Rosetta 2.",
                    es: "Traducción JIT y caché AOT de instrucciones x86 y x86-64 a ARM64 nativo sin Rosetta 2.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "fex-upstream",
                        name: "FEX-Emu/FEX",
                        license: "MIT",
                        role: L10n.t(
                            en: "Fast x86/x86-64 emulator for ARM64EC and WoW64.",
                            es: "Emulador rápido x86/x86-64 para ARM64EC y WoW64.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/FEX-Emu/FEX")!
                    ),
                    NoticeComponent(
                        id: "fex-blackwine-branch",
                        name: L10n.t(
                            en: "Branch blackwine/fex (JoseHuertasDev/MetalSharp-Wine)",
                            es: "Rama blackwine/fex (JoseHuertasDev/MetalSharp-Wine)",
                            language: language
                        ),
                        license: "MIT",
                        role: L10n.t(
                            en: "macOS 27 build configuration with Hardware TSO and AOT cache.",
                            es: "Compilación y ajustes para macOS 27 con Hardware TSO y caché AOT.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/JoseHuertasDev/MetalSharp-Wine/tree/blackwine/fex")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "mullion-dxmt",
                title: L10n.t(en: "Mullion & DXMT", es: "Mullion y DXMT", language: language),
                note: L10n.t(
                    en: "Direct translation from Direct3D 10, 11, and 12 to Apple Metal 4 and Metal 3.2, plus MetalFX.",
                    es: "Traducción directa de Direct3D 10, 11 y 12 a Apple Metal 4 y Metal 3.2, más MetalFX.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "mullion-upstream",
                        name: "dttdrv/mullion",
                        license: "GNU LGPL-2.1-or-later / MIT / zlib",
                        role: L10n.t(
                            en: "DX12-to-Metal engine with Metal 4, MetalFX, and DXIL support.",
                            es: "Motor DX12 a Metal con soporte de Metal 4, MetalFX y DXIL.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/dttdrv/mullion")!
                    ),
                    NoticeComponent(
                        id: "dxmt-upstream",
                        name: "3Shain/dxmt",
                        license: "GNU LGPL-2.1-or-later / MIT / zlib",
                        role: L10n.t(
                            en: "Direct3D 10/11-to-Metal translation layer.",
                            es: "Capa de traducción Direct3D 10/11 sobre Metal.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/3Shain/dxmt")!
                    ),
                    NoticeComponent(
                        id: "mullion-fork",
                        name: "Fork JoseHuertasDev/mullion",
                        license: "GNU LGPL-2.1-or-later / MIT / zlib",
                        role: L10n.t(
                            en: "Per-generation Apple Silicon tuning patches and HUD-free metrics.",
                            es: "Parches de rendimiento por generación Apple Silicon y métricas sin HUD.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/JoseHuertasDev/mullion")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "alloy",
                title: "Alloy",
                note: L10n.t(
                    en: "Apple Silicon UX reference, dxmt-alloy patches, and libAlloyFrameGen frame generation.",
                    es: "Referencia de UX para Apple Silicon, parches dxmt-alloy y generación de cuadros libAlloyFrameGen.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "flakeidea-alloy",
                        name: "FlakeIdea/alloy",
                        license: "GNU GPL-3.0 / LGPL-2.1-or-later",
                        role: L10n.t(
                            en: "UX patterns, dxmt-alloy ports, and optional libAlloyFrameGen library.",
                            es: "Patrones de arquitectura, parches dxmt-alloy y biblioteca opcional libAlloyFrameGen.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/FlakeIdea/alloy")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "winemetalgl",
                title: "WineMetalGL",
                note: L10n.t(
                    en: "OpenGL-over-Metal support for classic engines and games.",
                    es: "Soporte OpenGL sobre Metal para juegos y motores clásicos.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "metalsharp-winemetalgl",
                        name: "metalsharp/WineMetalGL",
                        license: "GNU LGPL-3.0",
                        role: L10n.t(
                            en: "Native translation of OpenGL calls onto Metal.",
                            es: "Traducción nativa de llamadas OpenGL a Metal.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/metalsharp/WineMetalGL")!
                    ),
                ]
            ),
            NoticeGroup(
                id: "toolchain-deps",
                title: L10n.t(
                    en: "Runtime dependencies & toolchains",
                    es: "Dependencias de runtime y toolchains",
                    language: language
                ),
                note: L10n.t(
                    en: ".NET support, TLS encryption, typography, input handling, shaders, and cross-compilation libraries.",
                    es: "Bibliotecas de soporte .NET, cifrado TLS, tipografía, entrada/salida, shaders y compilación.",
                    language: language
                ),
                components: [
                    NoticeComponent(
                        id: "wine-mono",
                        name: "Wine Mono",
                        license: "GNU LGPL / MIT / BSD",
                        role: L10n.t(
                            en: ".NET Framework and CLR runtime for Windows applications.",
                            es: "Entorno .NET Framework y CLR para aplicaciones Windows.",
                            language: language
                        ),
                        url: URL(string: "https://gitlab.winehq.org/mono/wine-mono")!
                    ),
                    NoticeComponent(
                        id: "fidelityfx-sdk",
                        name: "AMD FidelityFX SDK headers",
                        license: "MIT",
                        role: L10n.t(
                            en: "ffx_api headers used for FSR-to-MetalFX compatibility.",
                            es: "Cabeceras ffx_api utilizadas para compatibilidad FSR → MetalFX.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK")!
                    ),
                    NoticeComponent(
                        id: "gnutls",
                        name: "GnuTLS",
                        license: "GNU LGPL-2.1-or-later",
                        role: L10n.t(
                            en: "HTTPS/TLS support for Windows clients, stores, and launchers.",
                            es: "Soporte HTTPS/TLS para clientes, tiendas y lanzadores Windows.",
                            language: language
                        ),
                        url: URL(string: "https://www.gnutls.org")!
                    ),
                    NoticeComponent(
                        id: "freetype",
                        name: "FreeType",
                        license: "FTL / GNU GPL-2.0",
                        role: L10n.t(
                            en: "Font rendering and ClearType in the graphics subsystem.",
                            es: "Renderizado de fuentes y ClearType en el subsistema gráfico.",
                            language: language
                        ),
                        url: URL(string: "https://freetype.org")!
                    ),
                    NoticeComponent(
                        id: "sdl2",
                        name: "SDL2",
                        license: "zlib",
                        role: L10n.t(
                            en: "Controller, gamepad, and input event layer.",
                            es: "Capa de controles, gamepads y eventos de entrada.",
                            language: language
                        ),
                        url: URL(string: "https://www.libsdl.org")!
                    ),
                    NoticeComponent(
                        id: "llvm-mingw",
                        name: "llvm-mingw",
                        license: "ISC / Apache-2.0 with LLVM Exception",
                        role: L10n.t(
                            en: "PE/ARM64EC/x86_64 cross-compiler toolchain for engine DLLs.",
                            es: "Toolchain cruzado PE/ARM64EC/x86_64 para compilar DLLs del motor.",
                            language: language
                        ),
                        url: URL(string: "https://github.com/mstorsjo/llvm-mingw")!
                    ),
                    NoticeComponent(
                        id: "llvm",
                        name: "LLVM",
                        license: "Apache-2.0 with LLVM Exception",
                        role: L10n.t(
                            en: "Compiler and shader/code optimization infrastructure.",
                            es: "Infraestructura de compilación y optimización de shaders/código.",
                            language: language
                        ),
                        url: URL(string: "https://llvm.org")!
                    ),
                ]
            ),
        ]
    }

    public static var noticeMarkdown: String {
        localizedNoticeMarkdown()
    }

    public static func localizedNoticeMarkdown(language: ResolvedLanguage? = nil) -> String {
        var lines: [String] = [
            "# Open-Source Notices & Attribution",
            "",
            L10n.t(
                en: "`BlackWine` is free software licensed under **GNU General Public License v3.0 or later** (`LICENSE`).",
                es: "`BlackWine` es software libre licenciado bajo **GNU General Public License v3.0 or later** (`LICENSE`).",
                language: language
            ),
            "",
            localizedIntro(language: language),
            "",
        ]

        for group in localizedGroups(language: language) {
            lines.append("## \(group.title)")
            lines.append("")
            lines.append(group.note)
            lines.append("")
            for component in group.components {
                lines.append("- [\(component.name)](\(component.url.absoluteString)) (\(component.license)): \(component.role)")
            }
            lines.append("")
        }

        lines.append("## Clean-Room & Technical Telemetry Notice")
        lines.append("")
        lines.append(L10n.t(
            en: "- This software is provided **AS IS**, without warranty of any kind.",
            es: "- Este software se entrega **AS IS**, sin garantía de ningún tipo.",
            language: language
        ))
        lines.append(L10n.t(
            en: "- **Zero proprietary Apple translation components:** BlackWine contains zero proprietary Apple translation frameworks or binaries; the entire graphics stack runs on open-source code (Wine, FEX, Mullion/DXMT, WineMetalGL, and native macOS Metal).",
            es: "- **Cero componentes propietarios de Apple:** BlackWine contiene cero frameworks o binarios de traducción propietarios de Apple; toda la pila gráfica corre sobre código abierto (Wine, FEX, Mullion/DXMT, WineMetalGL y Metal nativo de macOS).",
            language: language
        ))
        lines.append(L10n.t(
            en: "- **Anonymized technical telemetry:** per the Terms of Use, official builds send anonymous technical diagnostics (hardware, aggregated FPS/frame time metrics, and redacted crash signatures) when a session ends or fails, with zero personal files, tokens, usernames, or IP addresses. In source builds without `BLACKWINE_TELEMETRY_URL`, telemetry stays completely disabled.",
            es: "- **Telemetría técnica anonimizada:** según los Términos de uso, las compilaciones oficiales envían diagnósticos técnicos anónimos (hardware, métricas agregadas de FPS/frame time y firmas redactadas de fallos) al cerrar una sesión o producirse un error, sin archivos personales, tokens, nombres de usuario ni direcciones IP. En compilaciones desde código fuente sin `BLACKWINE_TELEMETRY_URL`, el envío permanece completamente desactivado.",
            language: language
        ))
        lines.append(L10n.t(
            en: "- **GPL/LGPL source code:** all forks and modifications are available at [https://github.com/JoseHuertasDev/blackwine](https://github.com/JoseHuertasDev/blackwine).",
            es: "- **Código fuente GPL/LGPL:** todos los forks y modificaciones están disponibles en [https://github.com/JoseHuertasDev/blackwine](https://github.com/JoseHuertasDev/blackwine).",
            language: language
        ))

        return lines.joined(separator: "\n") + "\n"
    }
}
