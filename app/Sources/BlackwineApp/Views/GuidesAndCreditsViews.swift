// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct GraphicsGuideSheet: View {
    @State private var moreBelow = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var refreshRate: Int {
        MacConditions.currentRefreshRate()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(model.t(
                    en: "Select a game in Library → Advanced options for MetalFX and the FPS counter (frames per second). MetalFX and FSR scale a lower resolution image. Look in the game’s graphics settings for FSR and Frame Generation, which adds intermediate frames, if supported.",
                    es: "En Biblioteca, elegí un juego → Opciones avanzadas para ver MetalFX y el medidor de FPS (cuadros por segundo). MetalFX y FSR amplían una imagen de menor resolución. En los ajustes gráficos del juego buscá FSR y generación de cuadros (Frame Generation), que intercala imágenes, si están disponibles."
                )).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(GraphicsGuide.steps(
                    displayRefreshRate: refreshRate,
                    language: model.resolvedLanguage
                )) { step in
                    BWSurfaceCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 9) {
                                Image(systemName: step.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(BWTheme.emberBright)
                                Text(step.title)
                                    .font(BWTypography.headline)
                                    .foregroundStyle(.white)
                            }
                            ForEach(step.paragraphs, id: \.self) { paragraph in
                                Text(paragraph)
                                    .font(BWTypography.subheadline)
                                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                                    .foregroundStyle(Color.white.opacity(0.76))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(22)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY < geometry.contentSize.height - 4
        } action: { _, more in moreBelow = more }
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
        .safeAreaInset(edge: .top, spacing: 0) {
            BWSheetChromeBar(edge: .top) {
                HStack(spacing: 12) {
                    BWBrandMark(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.t(en: "Graphics Guide", es: "Guía gráfica"))
                            .font(BWTypography.title)
                            .tracking(BWTypography.titleTracking)
                            .foregroundStyle(.white)
                        Text(model.t(
                            en: "For your Mac (\(refreshRate) Hz display).",
                            es: "Para tu Mac (pantalla de \(refreshRate) Hz)."
                        ))
                        .font(BWTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.60))
                        .monospacedDigit()
                    }
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BWSheetChromeBar(edge: .bottom) {
                HStack {
                    if moreBelow { MoreBelowHint() }
                    Spacer()
                    Button(model.t(en: "Close", es: "Cerrar")) {
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
        }
        .frame(width: 600, height: 560)
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
    }
}

struct OpenSourceNoticesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let primary = model.primarySupportPlatform
        let secondary = model.secondarySupportPlatform
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(OpenSourceNotices.localizedIntro(language: model.resolvedLanguage))
                    .font(BWTypography.body)
                    .lineSpacing(BWTypography.bodyLineSpacing)
                    .foregroundStyle(Color.white.opacity(0.84))

                ForEach(OpenSourceNotices.localizedGroups(language: model.resolvedLanguage)) { group in
                    BWSurfaceCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.title)
                                .font(BWTypography.headline)
                                .foregroundStyle(.white)
                            Text(group.note)
                                .font(BWTypography.caption)
                                .lineSpacing(BWTypography.captionLineSpacing)
                                .foregroundStyle(Color.white.opacity(0.62))
                                .fixedSize(horizontal: false, vertical: true)

                            Divider().overlay(Color.white.opacity(0.08))

                            ForEach(group.components) { component in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .center, spacing: 8) {
                                        Link(destination: component.url) {
                                            HStack(spacing: 4) {
                                                Text(component.name)
                                                    .font(BWTypography.subheadline)
                                                    .fontWeight(.semibold)
                                                    .foregroundStyle(BWTheme.emberBright)
                                                Image(systemName: "arrow.up.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(BWTheme.emberBright.opacity(0.85))
                                            }
                                        }
                                        Spacer()
                                        Text(component.license)
                                            .font(BWTypography.monoMicro)
                                            .foregroundStyle(Color.white.opacity(0.82))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.white.opacity(0.08), in: Capsule())
                                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                                    }
                                    Text(component.role)
                                        .font(BWTypography.caption)
                                        .lineSpacing(BWTypography.captionLineSpacing)
                                        .foregroundStyle(Color.white.opacity(0.68))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.t(en: "Source Code & License", es: "Código fuente y licencias"))
                            .font(BWTypography.headline)
                            .foregroundStyle(.white)
                        Text(model.t(
                            en: "No proprietary Apple translation frameworks. Provided AS IS under GNU GPL-3.0-or-later. All fork source code is at github.com/JoseHuertasDev/blackwine.",
                            es: "Sin frameworks propietarios de traducción de Apple. Se entrega tal cual (AS IS) bajo GNU GPL-3.0-or-later. Todo el código de nuestros forks está en github.com/JoseHuertasDev/blackwine."
                        ))
                        .font(BWTypography.caption)
                        .lineSpacing(BWTypography.captionLineSpacing)
                        .foregroundStyle(Color.white.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(22)
        }
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
        .safeAreaInset(edge: .top, spacing: 0) {
            BWSheetChromeBar(edge: .top) {
                HStack(spacing: 12) {
                    BWBrandMark(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.t(en: "Open-Source Credits & Licenses", es: "Créditos y licencias open source"))
                            .font(BWTypography.title)
                            .tracking(BWTypography.titleTracking)
                            .foregroundStyle(.white)
                        Text(model.t(
                            en: "Open-source projects inside BlackWine.",
                            es: "Proyectos open source que usa BlackWine."
                        ))
                        .font(BWTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.60))
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.open(SupportLinks.githubRepoURL)
                    } label: {
                        Label("GitHub", systemImage: "arrow.up.right.square")
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BWSheetChromeBar(edge: .bottom) {
                HStack(spacing: 10) {
                    Button {
                        NSWorkspace.shared.open(primary.url)
                    } label: {
                        Label(
                            primary.primaryLabel(language: model.resolvedLanguage),
                            systemImage: primary.systemImage
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))

                    Button {
                        NSWorkspace.shared.open(secondary.url)
                    } label: {
                        Label(
                            secondary.shortLabel(language: model.resolvedLanguage),
                            systemImage: secondary.systemImage
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .subtle))

                    Spacer()

                    Button(model.t(en: "Close", es: "Cerrar")) {
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
        }
        .frame(width: 640, height: 580)
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
    }
}

struct TermsSheet: View {
    @State private var moreBelow = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(TermsOfUse.localizedIntro(language: model.resolvedLanguage))
                    .font(BWTypography.body)
                    .lineSpacing(BWTypography.bodyLineSpacing)
                    .foregroundStyle(Color.white.opacity(0.84))

                ForEach(TermsOfUse.localizedSections(language: model.resolvedLanguage)) { section in
                    BWSurfaceCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: section.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(BWTheme.emberBright)
                                Text(section.title)
                                    .font(BWTypography.headline)
                                    .foregroundStyle(.white)
                            }
                            ForEach(section.paragraphs, id: \.self) { paragraph in
                                Text(paragraph)
                                    .font(BWTypography.subheadline)
                                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                                    .foregroundStyle(Color.white.opacity(0.76))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(22)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY < geometry.contentSize.height - 4
        } action: { _, more in moreBelow = more }
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
        .safeAreaInset(edge: .top, spacing: 0) {
            BWSheetChromeBar(edge: .top) {
                HStack(spacing: 12) {
                    BWBrandMark(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TermsOfUse.localizedTitle(language: model.resolvedLanguage))
                            .font(BWTypography.title)
                            .tracking(BWTypography.titleTracking)
                            .foregroundStyle(.white)
                        Text(model.t(
                            en: "Updated: \(TermsOfUse.localizedUpdatedDate(language: model.resolvedLanguage))",
                            es: "Actualizado: \(TermsOfUse.localizedUpdatedDate(language: model.resolvedLanguage))"
                        ))
                        .font(BWTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.60))
                        .monospacedDigit()
                    }
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BWSheetChromeBar(edge: .bottom) {
                HStack {
                    if moreBelow { MoreBelowHint() }
                    Spacer()
                    Button(model.t(en: "Close", es: "Cerrar")) {
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
            }
        }
        .frame(width: 600, height: 560)
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
    }
}

struct MoreBelowHint: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Label(model.t(en: "Scroll for more", es: "Desplazate para ver más"), systemImage: "arrow.down")
            .font(.callout).foregroundStyle(.secondary)
    }
}
