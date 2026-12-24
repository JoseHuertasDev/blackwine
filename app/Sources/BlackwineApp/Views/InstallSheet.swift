// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct InstallSheet: View {
    let analysis: WindowsEntryAnalysis
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var appName: String
    @State private var treatAsInstaller: Bool
    @State private var createShortcut: Bool
    @State private var previewIcon: NSImage?
    @State private var installWithoutRegistration = false

    private var installsComponent: Bool {
        treatAsInstaller && installWithoutRegistration
    }

    private var isNameEmpty: Bool {
        appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayTitleName: String {
        isNameEmpty ? analysis.suggestedName : appName
    }

    init(analysis: WindowsEntryAnalysis) {
        self.analysis = analysis
        _appName = State(initialValue: analysis.suggestedName)
        _treatAsInstaller = State(initialValue: analysis.isInstaller)
        _createShortcut = State(initialValue: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                iconPreview
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.lastInstalledApp?.name ?? (treatAsInstaller
                        ? model.t(en: "Install \(displayTitleName)", es: "Instalar \(displayTitleName)")
                        : model.t(en: "Open \(displayTitleName)", es: "Abrir \(displayTitleName)")
                    ))
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .lineLimit(1)

                    Text(treatAsInstaller
                        ? model.t(
                            en: "Installed apps share Windows dependencies.",
                            es: "Las apps instaladas comparten las dependencias de Windows."
                        )
                        : model.t(
                            en: "Open once or keep it in your Library.",
                            es: "Abrilo una vez o guardalo en Biblioteca."
                        )
                    )
                    .font(BWTypography.subheadline)
                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            switch InstallationSheetState(
                installed: model.lastInstalledApp, autoStartedID: model.autoStartedAppID,
                installing: model.isInstalling, message: model.installProgressText
            ) {
            case let .ready(installed, canOpen):
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(BWTheme.liveGreen)
                        Text(model.installationReceipt(installed, wantedShortcut: createShortcut))
                            .font(BWTypography.headline)
                    }
                    if canOpen { SteamLaunchChoice(app: installed) }
                    HStack {
                        Spacer()
                        Button(model.t(en: "Close", es: "Cerrar")) {
                            model.lastInstalledApp = nil
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        .keyboardShortcut(.cancelAction)
                        if canOpen {
                            Button(installed.isSteamClient ? model.t(en: "View games", es: "Ver juegos")
                                                         : model.t(en: "Open Now", es: "Abrir ahora")) {
                                model.lastInstalledApp = nil
                                dismiss()
                                model.openFromLibrary(installed)
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            case .progress:
                InstallationActivity(compact: false)
            case .form:
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.t(en: "Name", es: "Nombre"))
                            .font(BWTypography.caption)
                            .foregroundStyle(.secondary)
                        TextField(model.t(en: "App name", es: "Nombre de la app"), text: $appName)
                            .textFieldStyle(.roundedBorder)
                        if isNameEmpty {
                            Text(model.t(
                                en: "Will use file name: \(analysis.suggestedName)",
                                es: "Se usará el nombre del archivo: \(analysis.suggestedName)"
                            ))
                            .font(BWTypography.caption)
                            .lineSpacing(BWTypography.captionLineSpacing)
                            .foregroundStyle(Color.white.opacity(0.56))
                            .transition(.opacity)
                        }
                    }

                    if analysis.kind != .msiInstaller {
                        Picker(model.t(en: "How to open", es: "Cómo abrirlo"), selection: $treatAsInstaller) {
                            Text(model.t(en: "Install on this Mac", es: "Instalar en esta Mac")).tag(true)
                            Text(model.t(en: "Open without installing", es: "Abrir sin instalar")).tag(false)
                        }
                        .pickerStyle(.segmented)
                    }

                    if treatAsInstaller {
                        Toggle(model.t(en: "Install a dependency", es: "Instalar una dependencia"),
                               isOn: $installWithoutRegistration)
                    }

                    #if !STEAM_LAB
                    if !installsComponent {
                        Toggle(
                            model.t(en: "Add to Applications", es: "Agregar a mis Aplicaciones"),
                            isOn: $createShortcut
                        )
                        .font(BWTypography.body)
                        .tint(BWTheme.ember)
                    }
                    #endif
                }

                HStack {
                    if !treatAsInstaller {
                        Button(model.t(en: "Open Once", es: "Solo abrir una vez")) {
                            model.runPortableOnce(url: analysis.url)
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .subtle))
                    }
                    Spacer()
                    Button(model.t(en: "Cancel", es: "Cancelar")) {
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                    .keyboardShortcut(.cancelAction)

                    Button(treatAsInstaller
                        ? model.t(en: "Install", es: "Instalar")
                        : model.t(en: "Add & open", es: "Agregar y abrir")
                    ) {
                        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let userEditedName = !trimmed.isEmpty && trimmed != analysis.suggestedName
                        model.installWindowsEntry(
                            url: analysis.url,
                            name: trimmed.isEmpty ? analysis.suggestedName : trimmed,
                            asInstaller: treatAsInstaller,
                            createMacShortcut: createShortcut,
                            preferShortcutName: !userEditedName,
                            installWithoutRegistration: installsComponent
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.isInstalling)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.lastInstalledApp?.id)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: isNameEmpty)
        .alert(item: $model.alert) { item in
            Alert(title: Text(item.title), message: Text(item.message))
        }
        .onAppear {
            #if STEAM_LAB
            createShortcut = false
            #else
            createShortcut = model.settings.createMacShortcutsByDefault
            #endif
        }
        .task {
            if analysis.url.pathExtension.lowercased() == "exe",
               let extracted = try? PEIconExtractor.extract(from: analysis.url),
               let img = NSImage(data: extracted.pngData) {
                previewIcon = img
            }
        }
    }

    @ViewBuilder
    private var iconPreview: some View {
        if let previewIcon {
            Image(nsImage: previewIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(reduceTransparency ? BWTheme.obsidianCard : BWTheme.crimson.opacity(0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(BWTheme.ember.opacity(0.32), lineWidth: 0.75)
                    )
                Image(systemName: treatAsInstaller ? "shippingbox.fill" : "macwindow")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(BWTheme.emberBright)
            }
            .frame(width: 54, height: 54)
        }
    }
}

struct InstallationActivity: View {
    let compact: Bool
    @EnvironmentObject private var model: AppModel

    private var progress: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(model.installProgressText ?? model.installationName)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer(minLength: 0)
            Text(model.installationStarted, style: .timer).monospacedDigit().fixedSize()
                .foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }

    private var showInstaller: some View {
        Button(model.t(en: "Show installer", es: "Mostrar instalador")) { model.showInstaller() }
            .buttonStyle(BWPressButtonStyle(variant: .secondary))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                HStack(spacing: 14) {
                    Button { model.showInstallationDetails.toggle() } label: {
                        HStack {
                            progress
                            Label(model.showInstallationDetails ? model.t(en: "Less", es: "Menos") : model.t(en: "Details", es: "Detalles"),
                                  systemImage: model.showInstallationDetails ? "chevron.down" : "chevron.up")
                                .foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if model.canShowInstaller { showInstaller }
                }
            } else {
                progress
            }
            if !compact || model.showInstallationDetails {
                Text(explanation).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !compact {
                HStack {
                    if model.canShowInstaller { showInstaller }
                    Spacer()
                    Button(model.t(en: "Continue in background", es: "Seguir en segundo plano")) {
                        model.pendingEntry = nil
                        model.pendingExistingEntry = nil
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                }
            }
        }
    }

    private var explanation: String {
        switch model.installStage {
        case .installing, .checking:
            model.t(en: "Check the installer for any remaining steps.",
                    es: "Revisá si el instalador pide algún paso más.")
        case .adding:
            model.t(en: "Preparing the icon and saving the Library entry.", es: "Preparando el ícono y guardando la entrada en Biblioteca.")
        default:
            model.t(en: "First setup can take a few minutes. macOS may ask for permission in another window. The timer shows elapsed time.",
                    es: "La primera preparación puede llevar unos minutos. macOS podría pedir permiso en otra ventana. El reloj muestra el tiempo transcurrido.")
        }
    }
}
