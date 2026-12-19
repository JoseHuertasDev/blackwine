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
                    Text(treatAsInstaller
                        ? model.t(en: "Install \(displayTitleName)", es: "Instalar \(displayTitleName)")
                        : model.t(en: "Open \(displayTitleName)", es: "Abrir \(displayTitleName)")
                    )
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .lineLimit(1)

                    Text(treatAsInstaller
                        ? model.t(
                            en: "Installs in BlackWine and shows up in Applications.",
                            es: "Se instala en BlackWine y queda en Aplicaciones."
                        )
                        : model.t(
                            en: "Open it directly or add a shortcut to Applications.",
                            es: "Abrilo directo o sumá un acceso a Aplicaciones."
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
                        Text(model.t(
                            en: "\(installed.name) is ready.",
                            es: "\(installed.name) quedó lista."
                        ))
                        .font(BWTypography.headline)
                    }
                    HStack {
                        Spacer()
                        Button(model.t(en: "Close", es: "Cerrar")) {
                            model.lastInstalledApp = nil
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        .keyboardShortcut(.cancelAction)
                        if canOpen {
                            Button(model.t(en: "Open Now", es: "Abrir ahora")) {
                                model.lastInstalledApp = nil
                                dismiss()
                                model.launch(installed)
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            case .progress(let message):
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(message ?? model.t(en: "Preparing…", es: "Preparando…"))
                        .font(BWTypography.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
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

                    Toggle(
                        model.t(en: "Add to Applications", es: "Agregar a mis Aplicaciones"),
                        isOn: $createShortcut
                    )
                    .font(BWTypography.body)
                    .tint(BWTheme.ember)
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
                        : model.t(en: "Open", es: "Abrir")
                    ) {
                        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let userEditedName = !trimmed.isEmpty && trimmed != analysis.suggestedName
                        model.installWindowsEntry(
                            url: analysis.url,
                            name: trimmed.isEmpty ? analysis.suggestedName : trimmed,
                            asInstaller: treatAsInstaller,
                            createMacShortcut: createShortcut,
                            preferShortcutName: !userEditedName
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
        .onAppear {
            createShortcut = model.settings.createMacShortcutsByDefault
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
