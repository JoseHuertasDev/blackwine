// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct OnboardingSheet: View {
    @State private var moreBelow = false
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
        default:
            systemAndEngineStep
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
        step == 1 ? model.t(en: "Terms and privacy", es: "Términos y privacidad")
                  : model.t(en: "Set up this Mac", es: "Prepará tu Mac")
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

                let sections = TermsOfUse.localizedSections(language: model.resolvedLanguage)
                ForEach(sections.filter { $0.id == "anonymous-telemetry" } + sections.filter { $0.id != "anonymous-telemetry" }) { section in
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
                                Text(model.isSystemReady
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

                            #if !STEAM_LAB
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
                            #endif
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
        if !model.hasCompletedInitialRuntimeCheck { return model.t(en: "Checking…", es: "Comprobando…") }
        #if STEAM_LAB
        if model.runtime == nil { return model.t(en: "The bundled engine is missing.", es: "No se encontró el motor incluido en la app.") }
        #endif
        if model.runtime != nil && !model.isSystemReady {
            return model.t(en: "Check the requirements before launching.", es: "Revisá los requisitos antes de abrir una app.")
        }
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
            es: "No se encontró el motor. Elegí la carpeta del motor para continuar."
        )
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
                if moreBelow { MoreBelowHint() }
                Spacer()

                Button(model.t(en: "Agree & Continue", es: "Aceptar y continuar")) {
                    model.acceptTermsAndContinue()
                    if model.isSystemReady { model.finishOnboarding(); return }
                    movingForward = true
                    withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                        step = 2
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .keyboardShortcut(.defaultAction)
            } else {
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

                Button(model.isSystemReady ? model.t(en: "Open Library", es: "Ir a Biblioteca")
                                           : model.t(en: "Browse only", es: "Solo explorar")) {
                    model.finishOnboarding()
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .disabled(model.isDownloadingRuntime)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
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
