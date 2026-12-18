// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct OnboardingSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Int = 1
    @State private var movingForward = true

    private var needsTermsAcceptance: Bool {
        model.settings.acceptedTermsVersion < TermsOfUse.currentVersion
    }

    private var stepTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 1:
            termsStep
        case 2:
            systemAndEngineStep
        default:
            readyStep
        }
    }

    var body: some View {
        ZStack {
            stepContent
                .id(step)
                .transition(stepTransition)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .safeAreaInset(edge: .top, spacing: 0) {
            BWSheetChromeBar(edge: .top) {
                headerBar
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BWSheetChromeBar(edge: .bottom) {
                footerBar
            }
        }
        .frame(width: 620, height: 560)
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(needsTermsAcceptance)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: step)
        .onAppear {
            step = needsTermsAcceptance ? 1 : 2
            model.refreshSystemChecks()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            BWBrandMark(size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("BlackWine")
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)
                Text(stepSubtitle)
                    .font(BWTypography.caption)
                    .foregroundStyle(Color.white.opacity(0.60))
                    .monospacedDigit()
            }

            Spacer()

            HStack(spacing: 5) {
                ForEach(1...3, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? BWTheme.emberBright : (index < step ? BWTheme.liveGreen.opacity(0.75) : Color.white.opacity(0.16)))
                        .frame(width: index == step ? 20 : 8, height: 6)
                }
            }
            .padding(.trailing, 8)

            Picker(
                model.t(en: "Language", es: "Idioma"),
                selection: Binding(
                    get: { model.settings.language },
                    set: {
                        model.settings.language = $0
                        model.saveSettings()
                    }
                )
            ) {
                Text(model.t(en: "Auto", es: "Auto")).tag(AppLanguage.system)
                Text("EN").tag(AppLanguage.en)
                Text("ES").tag(AppLanguage.es)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 146)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var stepSubtitle: String {
        switch step {
        case 1:
            return model.t(en: "Step 1 of 3 · Terms", es: "Paso 1 de 3 · Términos")
        case 2:
            return model.t(en: "Step 2 of 3 · This Mac", es: "Paso 2 de 3 · Tu Mac")
        default:
            return model.t(en: "Step 3 of 3 · Ready", es: "Paso 3 de 3 · Listo")
        }
    }

    // MARK: - Step 1: Terms & Telemetry

    private var termsStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(TermsOfUse.localizedTitle(language: model.resolvedLanguage))
                        .font(BWTypography.title)
                        .tracking(BWTypography.titleTracking)
                        .foregroundStyle(.white)
                    Text(model.t(
                        en: "Updated: \(TermsOfUse.localizedUpdatedDate(language: model.resolvedLanguage))",
                        es: "Actualizado: \(TermsOfUse.localizedUpdatedDate(language: model.resolvedLanguage))"
                    ))
                    .font(BWTypography.caption)
                    .foregroundStyle(Color.white.opacity(0.50))
                    .monospacedDigit()
                }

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
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
    }

    // MARK: - Step 2: This Mac & Engine

    private var systemAndEngineStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.t(
                    en: "This Mac",
                    es: "Tu Mac"
                ))
                .font(BWTypography.title)
                .tracking(BWTypography.titleTracking)
                .foregroundStyle(.white)

                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(model.systemReport.items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider().overlay(Color.white.opacity(0.08))
                            }
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: requirementSymbol(item.status))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(requirementColor(item.status))
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(BWTypography.headline)
                                        .foregroundStyle(.white)
                                    Text(item.detail)
                                        .font(BWTypography.subheadline)
                                        .lineSpacing(BWTypography.subheadlineLineSpacing)
                                        .foregroundStyle(Color.white.opacity(0.70))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(16)
                }

                BWSurfaceCard(glowTint: model.runtime != nil ? BWTheme.liveGreen : BWTheme.warnAmber) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Image(systemName: model.runtime != nil ? "checkmark.seal.fill" : "shippingbox.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(model.runtime != nil ? BWTheme.liveGreen : BWTheme.warnAmber)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.runtime != nil
                                    ? model.t(en: "Engine ready", es: "Motor listo")
                                    : model.t(en: "BlackWine Engine", es: "Motor de BlackWine")
                                )
                                .font(BWTypography.headline)
                                .foregroundStyle(.white)

                                Text(engineSubtitle)
                                    .font(BWTypography.subheadline)
                                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                                    .foregroundStyle(Color.white.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()

                            if model.runtime == nil && !model.isDownloadingRuntime {
                                if RuntimeDownloader.configuredComponentsURL() != nil {
                                    Button(model.t(en: "Install Engine", es: "Instalar motor")) {
                                        model.downloadRuntime()
                                    }
                                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                                } else {
                                    Button(model.t(en: "Choose Folder…", es: "Elegir carpeta…")) {
                                        pickCustomRuntimeFolder()
                                    }
                                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                                }
                            }
                        }

                        if model.isDownloadingRuntime {
                            VStack(alignment: .leading, spacing: 6) {
                                if let progress = model.runtimeDownloadProgress {
                                    ProgressView(value: progress)
                                        .tint(BWTheme.emberBright)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                if let status = model.runtimeDownloadStatus {
                                    Text(status)
                                        .font(BWTypography.caption)
                                        .foregroundStyle(Color.white.opacity(0.65))
                                        .monospacedDigit()
                                }
                            }
                        }

                        if let err = model.runtimeDownloadError {
                            Text(err)
                                .font(BWTypography.caption)
                                .lineSpacing(BWTypography.captionLineSpacing)
                                .foregroundStyle(Color(red: 0.98, green: 0.48, blue: 0.48))
                        }
                    }
                    .padding(16)
                }
            }
            .padding(22)
        }
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
    }

    private var engineSubtitle: String {
        if let runtime = model.runtime {
            if runtime.source == .bundled {
                if let ver = runtime.version {
                    return model.t(
                        en: "Version \(ver) · Included in BlackWine.app",
                        es: "Versión \(ver) · Incluido en BlackWine.app"
                    )
                }
                return model.t(
                    en: "Included in BlackWine.app · Ready to run Windows apps.",
                    es: "Incluido en BlackWine.app · Listo para correr apps de Windows."
                )
            }
            if let ver = runtime.version {
                return model.t(
                    en: "Version \(ver)",
                    es: "Versión \(ver)"
                )
            }
            return model.t(
                en: "Ready to run Windows apps.",
                es: "Listo para correr apps de Windows."
            )
        }
        if RuntimeDownloader.configuredComponentsURL() != nil {
            return model.t(
                en: "Download the BlackWine engine once (~200 MB).",
                es: "Descargá el motor de BlackWine una sola vez (~200 MB)."
            )
        }
        return model.t(
            en: "No engine found. Pick a runtime folder or build it from source.",
            es: "No se encontró el motor. Elegí una carpeta de runtime o compilalo desde el código."
        )
    }

    // MARK: - Step 3: Ready + Support

    private var readyStep: some View {
        let primary = model.primarySupportPlatform
        let secondary = model.secondarySupportPlatform
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(model.t(
                    en: "Ready",
                    es: "Listo"
                ))
                .font(BWTypography.title)
                .tracking(BWTypography.titleTracking)
                .foregroundStyle(.white)

                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 14) {
                        tipRow(
                            symbol: "folder.badge.plus",
                            title: model.t(
                                en: "Already have a game folder?",
                                es: "¿Ya tenés la carpeta del juego?"
                            ),
                            detail: model.t(
                                en: "Drop it here or click +. Your files stay where they are.",
                                es: "Arrastrala acá o tocá +. Tus archivos no se mueven ni se tocan."
                            )
                        )

                        Divider().overlay(Color.white.opacity(0.08))

                        tipRow(
                            symbol: "shippingbox.fill",
                            title: model.t(
                                en: "Have an installer?",
                                es: "¿Tenés un instalador?"
                            ),
                            detail: model.t(
                                en: "Double-click any .exe or .msi in Finder, or drop it here.",
                                es: "Hacé doble clic en un .exe o .msi desde Finder, o arrastralo acá."
                            )
                        )
                    }
                    .padding(16)
                }

                BWSurfaceCard(glowTint: BWTheme.crimson) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            BWSupportBadgeIcon(platform: primary, size: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.t(
                                    en: "Free and open source",
                                    es: "Gratis y open source"
                                ))
                                .font(BWTypography.headline)
                                .foregroundStyle(.white)
                                Text(primary.inviteCopy(language: model.resolvedLanguage))
                                    .font(BWTypography.subheadline)
                                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                                    .foregroundStyle(Color.white.opacity(0.75))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                NSWorkspace.shared.open(primary.url)
                            } label: {
                                Label(
                                    primary.primaryLabel(language: model.resolvedLanguage),
                                    systemImage: primary.systemImage
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))

                            Button {
                                NSWorkspace.shared.open(secondary.url)
                            } label: {
                                Label(
                                    secondary.shortLabel(language: model.resolvedLanguage),
                                    systemImage: secondary.systemImage
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(22)
        }
        .scrollContentBackground(.hidden)
        .bwScrollEdgeFade(top: 28, bottom: 28)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if step == 1 {
                Button(model.t(en: "Quit", es: "Salir")) {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                Spacer()

                Button(model.t(en: "Agree & Continue", es: "Aceptar y continuar")) {
                    model.acceptTermsAndContinue()
                    movingForward = true
                    withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                        step = 2
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .keyboardShortcut(.defaultAction)
            } else if step == 2 {
                Button(model.t(en: "Back", es: "Atrás")) {
                    movingForward = false
                    withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                        step = 1
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                Spacer()

                Button(model.t(en: "Refresh", es: "Volver a comprobar")) {
                    model.refreshSystemChecks()
                    model.refreshRuntime()
                }
                .buttonStyle(BWPressButtonStyle(variant: .subtle))

                Button(model.t(en: "Continue", es: "Continuar")) {
                    movingForward = true
                    withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                        step = 3
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .disabled(model.systemReport.isBlocked || model.isDownloadingRuntime)
                .keyboardShortcut(.defaultAction)
            } else {
                Button(model.t(en: "Back", es: "Atrás")) {
                    movingForward = false
                    withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                        step = 2
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                Spacer()

                Button(model.t(en: "Open Library", es: "Ir a la biblioteca")) {
                    model.finishOnboarding()
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private func tipRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(BWTheme.emberBright)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)
                Text(detail)
                    .font(BWTypography.subheadline)
                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func requirementSymbol(_ status: RequirementStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocked: return "xmark.octagon.fill"
        }
    }

    private func requirementColor(_ status: RequirementStatus) -> Color {
        switch status {
        case .ok: return BWTheme.liveGreen
        case .warning: return BWTheme.warnAmber
        case .blocked: return .red
        }
    }

    private func pickCustomRuntimeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            model.settings.customRuntimePath = url
            model.saveSettings()
        }
    }
}
