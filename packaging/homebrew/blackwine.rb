cask "blackwine" do
  version "1.0.0"
  sha256 :no_check # Replace with SHA-256 of BlackWine-<version>-arm64.dmg when tagging a release

  url "https://github.com/JoseHuertasDev/blackwine/releases/download/v#{version}/BlackWine-#{version}-arm64.dmg"
  name "BlackWine"
  desc "Native ARM64 Windows compatibility layer for Apple Silicon powered by Wine, FEX, and Mullion"
  homepage "https://github.com/JoseHuertasDev/blackwine"

  livecheck do
    url :url
    strategy :github_latest
  end

  # Requires macOS 27.0+ on Apple Silicon (M1 or newer; 16 GB unified memory recommended)
  depends_on arch: :arm64

  app "BlackWine.app"
  binary "#{appdir}/BlackWine.app/Contents/MacOS/blackwinectl"

  zap trash: [
    "~/Applications/BlackWine",
    "~/Library/Application Support/blackwine",
    "~/Library/Caches/blackwine",
    "~/Library/Preferences/io.blackwine.app.plist",
    "~/Library/Saved Application State/io.blackwine.app.savedState",
  ]

  caveats <<~EOS
    BlackWine requires macOS 27.0 or later on Apple Silicon (M1 or newer; 16 GB+ unified memory recommended for modern games).
    The signed ARM64 Wine + FEX + Mullion runtime is bundled inside BlackWine.app, with no Homebrew or extra downloads needed.
  EOS
end
