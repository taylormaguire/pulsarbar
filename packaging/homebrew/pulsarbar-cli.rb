# Homebrew Formula template for pulsarbar CLI (macOS Universal, Linux x64 & ARM64)
# Replace <VERSION> and SHA256 values from your GitHub Release SHA256SUMS.

class PulsarbarCli < Formula
  desc "Terminal TUI/CLI for AI usage limits, Claude statusLine, Prometheus metrics, and MCP"
  homepage "https://pulsarbar.dev/"
  version "<VERSION>"
  license "MIT"

  on_macos do
    url "https://github.com/taylormaguire/pulsarbar/releases/download/v#{version}/pulsarbar-macos-universal"
    sha256 "<SHA256_MACOS_UNIVERSAL>"
  end

  on_linux do
    on_intel do
      url "https://github.com/taylormaguire/pulsarbar/releases/download/v#{version}/pulsarbar-linux-x64"
      sha256 "<SHA256_LINUX_X64>"
    end
    on_arm do
      url "https://github.com/taylormaguire/pulsarbar/releases/download/v#{version}/pulsarbar-linux-arm64"
      sha256 "<SHA256_LINUX_ARM64>"
    end
  end

  def install
    binary = if OS.mac?
      "pulsarbar-macos-universal"
    elsif Hardware::CPU.arm?
      "pulsarbar-linux-arm64"
    else
      "pulsarbar-linux-x64"
    end
    bin.install binary => "pulsarbar"
  end

  test do
    assert_match "PULSARBAR", shell_output("#{bin}/pulsarbar --demo --once")
    assert_match "7d", shell_output("#{bin}/pulsarbar --demo --format claude-statusline")
  end
end
