// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import SwiftUI
import WebKit

/// The site handles sign-in. Only the explicit import button can read a games page.
struct SteamCommunitySheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = SteamGamesBrowser()
    @State private var reading = false
    @State private var pending: [UInt32: String] = [:]
    @State private var confirm = false
    let previous: [UInt32: String]
    let onImport: ([UInt32: String]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "lock.fill")
                Text(browser.host ?? "steamcommunity.com").font(.headline)
                Spacer()
                Button(model.t(en: "My games", es: "Mis juegos")) { browser.openGames() }.disabled(reading)
                Button(model.t(en: "Close", es: "Cerrar")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            SteamBrowserView(browser: browser)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay {
                    if browser.failed {
                        ContentUnavailableView {
                            Label(model.t(en: "Steam could not load", es: "No se pudo cargar Steam"), systemImage: "wifi.exclamationmark")
                        } actions: {
                            Button(model.t(en: "Retry", es: "Reintentar")) { browser.openGames() }
                        }
                        .background(BWTheme.obsidianBase)
                    }
                }
            Divider()
            HStack(spacing: 16) {
                if browser.loading || reading { ProgressView().controlSize(.small) }
                Text(reading ? model.t(en: "Reading game titles…", es: "Leyendo los títulos de los juegos…") : browser.unsupported
                     ? model.t(en: "No complete list found. Choose All Games in Steam and retry. Your saved list is unchanged.",
                               es: "No se encontró la lista completa. Elegí Todos los juegos en Steam y reintentá. Se conservó la lista anterior.")
                     : model.t(en: "Scroll to sign in. Only names and IDs are saved. Closing this window ends the web session.",
                               es: "Desplazate para entrar. Solo se guardan nombres e IDs. Al cerrar termina la sesión web."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(model.t(en: "Save games", es: "Guardar juegos")) {
                    reading = true
                    Task {
                        defer { reading = false }
                        guard let (games, partial) = await browser.readGames(), !Task.isCancelled else { return }
                        if partial || previous.keys.contains(where: { games[$0] == nil }) {
                            pending = games
                            confirm = true
                            return
                        }
                        onImport(games)
                        dismiss()
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .disabled(!browser.canRead || browser.loading || reading)
            }.padding(.horizontal, 14).padding(.vertical, 8).fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 690, idealWidth: 850, maxWidth: 1100, minHeight: 500, idealHeight: 540, maxHeight: 900)
        .onDisappear { browser.stop() }
        .alert(model.t(en: "Save \(pending.count) games?", es: "¿Guardar \(pending.count) juegos?"), isPresented: $confirm) {
            Button(model.t(en: "Cancel", es: "Cancelar"), role: .cancel) { pending = [:] }
            Button(model.t(en: "Save list", es: "Guardar lista")) {
                onImport(pending)
                dismiss()
            }
        } message: {
            Text(model.t(en: "Steam may have shown only some games. Saving will replace the local list. Installed games are kept.",
                         es: "Steam pudo mostrar solo parte de tus juegos. Guardar reemplaza la lista local. Los juegos instalados se conservan."))
        }
    }
}

private struct SteamBrowserView: NSViewRepresentable {
    let browser: SteamGamesBrowser

    func makeNSView(context: Context) -> WKWebView {
        browser.openGames()
        return browser.web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor
private final class SteamGamesBrowser: NSObject, ObservableObject, WKNavigationDelegate {
    let web: WKWebView
    @Published var host: String?
    @Published var loading = true
    @Published var failed = false
    @Published var unsupported = false
    @Published var canRead = false
    private var stopped = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.pageZoom = 0.9
        web.navigationDelegate = self
    }

    func openGames() {
        failed = false
        unsupported = false
        canRead = false
        loading = true
        web.load(URLRequest(url: SteamCommunity.gamesURL))
    }

    func stop() {
        stopped = true
        web.stopLoading()
        web.navigationDelegate = nil
    }

    func readGames() async -> ([UInt32: String], Bool)? {
        guard let url = web.url, SteamCommunity.isGamesPage(url), canRead, !stopped else { return nil }
        let result = try? await web.evaluateJavaScript(SteamCommunity.readGames)
        guard !stopped, web.url == url, !web.isLoading else { return nil }
        if let rows = result as? [String: String], let games = SteamCommunity.validated(rows) {
            return (games, false)
        }
        let rendered = try? await web.callAsyncJavaScript(SteamCommunity.readRenderedGames, arguments: [:],
                                                          in: nil, contentWorld: .defaultClient)
        guard !stopped, web.url == url, !web.isLoading, let rows = rendered as? [String: String],
              let games = SteamCommunity.validated(rows) else {
            unsupported = true
            return nil
        }
        return (games, true)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, SteamCommunity.allowsNavigation(url) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        canRead = false
        unsupported = false
        failed = false
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        host = webView.url?.host
        canRead = webView.url.map(SteamCommunity.isGamesPage) == true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        loading = false
        failed = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
}
