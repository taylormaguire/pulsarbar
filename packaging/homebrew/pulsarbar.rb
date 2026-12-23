# Homebrew Cask template for PULSARBAR (macOS menu bar app)
# Replace <VERSION> and <SHA256> from your GitHub Release SHA256SUMS.

cask "pulsarbar" do
  version "<VERSION>"
  sha256 "<SHA256>"

  url "https://github.com/taylormaguire/pulsarbar/releases/download/v#{version}/PULSARBAR-#{version}-macos-arm64.dmg",
      verified: "github.com/taylormaguire/pulsarbar/"
  name "PULSARBAR"
  desc "Local-first menu bar radar for AI usage limits, burn pace, and 26-week history"
  homepage "https://pulsarbar.dev/"

  depends_on macos: ">= :sonoma"

  app "PULSARBAR.app"

  zap trash: [
    "~/Library/Application Support/AI Bar",
    "~/Library/Caches/PULSARBAR",
    "~/Library/Preferences/com.taylor.aibar.plist",
  ]
end
