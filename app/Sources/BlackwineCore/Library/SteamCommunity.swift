// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// User-initiated import from Steam Community. No API key, login fields,
/// cookies or execution bridge between web content and Wine.
public enum SteamCommunity {
    public static let gamesURL = URL(string: "https://steamcommunity.com/my/games/?tab=all")!

    public static func allowsNavigation(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443)
            && ["steamcommunity.com", "store.steampowered.com", "login.steampowered.com"].contains(url.host?.lowercased() ?? "")
    }

    public static func isGamesPage(_ url: URL) -> Bool {
        guard allowsNavigation(url), url.host?.lowercased() == "steamcommunity.com",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.filter({ $0.name == "tab" }).map(\.value) == ["all"] else { return false }
        let parts = url.path.split(separator: "/")
        return parts == ["my", "games"] ||
            (parts.count == 3 && (parts.first == "profiles" || parts.first == "id") && parts.last == "games")
    }

    /// Old profiles embed the list in an attribute. Newer Steam builds use
    /// server-rendered loader data. Never treat a virtualized DOM subset as a full list.
    public static let readGames = #"""
    (() => {
      if (location.origin !== 'https://steamcommunity.com' ||
          !/(?:^\?|&)tab=all(?:&|$)/.test(location.search) ||
          !/^\/(my|(?:profiles|id)\/[^/]+)\/games\/?$/.test(location.pathname)) return null;
      const list = new Map();
      function games(rows) {
        if (!Array.isArray(rows)) return;
        for (const row of rows) {
          const id = Number(row?.appid ?? row?.app_id);
          const name = row?.name ?? row?.app_name;
          if (Number.isInteger(id) && id > 0 && id <= 4294967295 &&
              typeof name === 'string' && name.trim().length && name.length <= 512)
            list.set(String(id), name.trim());
        }
      }
      function unpack(value) {
        if (typeof value !== 'string') return value;
        try { return JSON.parse(value); } catch { return null; }
      }
      const config = document.getElementById('gameslist_config')?.getAttribute('data-profile-gameslist');
      games(unpack(config)?.rgGames);
      const inspect = (data, depth = 0, owned = false) => {
        if (!data || typeof data !== 'object' || depth > 6) return;
        if (owned && Array.isArray(data)) return games(data);
        for (const [key, value] of Object.entries(data)) {
          if (/^(?:rgGames|owned_games|ownedGames|rgOwnedGames|games)$/i.test(key)) games(unpack(value));
          else if (value && typeof value === 'object' && !/recommend|recent|wishlist|friend/i.test(key))
            inspect(value, depth + 1);
        }
      };
      for (const item of Object.values(window.SSR?.loaderData ?? {})) inspect(unpack(item));
      const queryData = unpack(window.SSR?.renderContext?.queryData);
      for (const query of queryData?.queries ?? []) {
        const key = String(query.queryKey?.[0]);
        if (/owned.?games|profile.?games|games.?list|^games$/i.test(key) &&
            !/recommend|recent|wishlist|friend/i.test(key)) inspect(unpack(query.state?.data), 0, true);
      }
      return list.size ? Object.fromEntries(list) : null;
    })()
    """#

    /// Fallback for a virtualized list. This can only identify rendered titles.
    /// Run in an isolated content world, then ask before saving a partial result.
    public static let readRenderedGames = #"""
    if (location.origin !== 'https://steamcommunity.com' ||
        !/(?:^\?|&)tab=all(?:&|$)/.test(location.search) ||
        !/^\/(my|(?:profiles|id)\/[^/]+)\/games\/?$/.test(location.pathname)) return null;
    const page = location.href;
    const selector = 'span > a[href^="https://store.steampowered.com/app/"]';
    let viewport = document.querySelector(selector);
    if (!viewport) return null;
    while (viewport && !(viewport.scrollHeight > viewport.clientHeight &&
           /auto|scroll/.test(getComputedStyle(viewport).overflowY))) viewport = viewport.parentElement;
    viewport ??= document.scrollingElement;
    if (!viewport || !viewport.clientHeight) return null;
    const initial = viewport.scrollTop;
    const list = new Map();
    try {
      viewport.scrollTop = 0;
      let bottom = 0;
      for (let i = 0; i < 320 && bottom < 3; i++) {
        await new Promise(resolve => setTimeout(resolve, 45));
        if (location.href !== page || !viewport.isConnected) return null;
        for (const link of document.querySelectorAll(selector)) {
          const match = link.href.match(/^https:\/\/store\.steampowered\.com\/app\/([1-9]\d{0,9})(?:[/?#]|$)/);
          const title = link.textContent.trim();
          if (match && title && title.length <= 512 && link.getClientRects().length)
            list.set(match[1], title);
        }
        const before = viewport.scrollTop;
        viewport.scrollTop += Math.max(1, Math.floor(viewport.clientHeight * 0.8));
        bottom = Math.abs(viewport.scrollTop - before) < 1 ? bottom + 1 : 0;
      }
      return list.size ? Object.fromEntries(list) : null;
    } finally {
      if (location.href === page) viewport.scrollTop = initial;
    }
    """#

    public static func validated(_ rows: [String: String]) -> [UInt32: String]? {
        guard !rows.isEmpty, rows.count <= 100_000 else { return nil }
        var result = [UInt32: String]()
        for (key, title) in rows {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = UInt32(key), id > 0, String(id) == key, !name.isEmpty,
                  name.utf8.count <= 2048, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                return nil
            }
            result[id] = name
        }
        return result
    }
}
