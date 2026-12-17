// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct InstallSheet: View {
    let analysis: WindowsEntryAnalysis
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var appName: String
    @State private var treatAsInstaller: Bool
    @State private var createShortcut: Bool
    @State private var previewIcon: NSImage?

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
                    Text(treatAsInstaller ? "Instalar \(appName)" : "Abrir \(appName)")
                        .font(BWTypography.title)
                        .tracking(BWTypography.titleTracking)
                        .lineLimit(1)
                    Text(treatAsInstaller
                        ? "Se instalará y aparecerá en tus Aplicaciones como cualquier app de Mac."
                        : "Podés abrirlo directamente o sumarlo a tus Aplicaciones.")
                        .font(BWTypography.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let installed = model.lastInstalledApp {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.green)
                        Text("\(installed.name) ya está lista para usar.")
                            .font(BWTypography.headline)
                    }
                    HStack {
                        Spacer()
                        Button("Cerrar") {
                            model.lastInstalledApp = nil
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        Button("Abrir ahora") {
                            model.lastInstalledApp = nil
                            dismiss()
                            model.launch(installed)
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                    }
                }
            } else if model.isInstalling {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(model.installProgressText ?? "Preparando…")
                        .font(BWTypography.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Nombre")
                            .font(BWTypography.caption)
                            .foregroundStyle(.secondary)
                        TextField("Nombre de la app", text: $appName)
                            .textFieldStyle(.roundedBorder)
                    }

                    if analysis.kind != .msiInstaller {
                        Picker("Cómo abrirlo", selection: $treatAsInstaller) {
                            Text("Instalar en esta Mac").tag(true)
                            Text("Abrir sin instalar").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }

                    Toggle("Agregar a mis Aplicaciones", isOn: $createShortcut)
                        .font(BWTypography.body)
                        .tint(BWTheme.ember)
                }

                HStack {
                    if !treatAsInstaller {
                        Button("Solo abrir una vez") {
                            model.runPortableOnce(url: analysis.url)
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .subtle))
                    }
                    Spacer()
                    Button("Cancelar") {
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))

                    Button(treatAsInstaller ? "Instalar" : "Abrir") {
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
                    .fill(BWTheme.crimson.opacity(0.18))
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
