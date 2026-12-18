class MagsafeLed < Formula
  desc "Programmable physical notification light API & CLI for Apple Silicon MagSafe 3 LED"
  homepage "https://github.com/scavin/magsafe-led"
  url "https://github.com/scavin/magsafe-led/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "REPLACE_WITH_RELEASE_TARBALL_SHA256"
  license "MIT"

  depends_on :macos
  depends_on arch: :arm64
  depends_on xcode: ["16.0", :build]

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release", "--arch", "arm64"
    bin_dir = Utils.safe_popen_read("swift", "build", "-c", "release", "--arch", "arm64", "--show-bin-path").strip

    bin.install "#{bin_dir}/magsafe-led"
    bin.install "#{bin_dir}/magsafe-led-api"
    bin.install "#{bin_dir}/magsafe-led-mcp"
    bin.install "#{bin_dir}/magsafe-led-demo"
    # Keep the privileged helper under libexec so LaunchDaemon never executes from user-writable Homebrew bin/
    libexec.install "#{bin_dir}/magsafe-led-helper"
  end

  def caveats
    <<~EOS
      To install the root privileged helper safely into /Library/PrivilegedHelperTools/
      and authorize your current macOS user for passwordless CLI / API / MCP access:

        sudo #{opt_bin}/magsafe-led install --helper-bin #{opt_libexec}/magsafe-led-helper --cli-bin #{opt_bin}/magsafe-led

      To uninstall the helper service and restore macOS LED control:

        sudo magsafe-led uninstall
    EOS
  end

  test do
    assert_match "magsafe-led", shell_output("#{bin}/magsafe-led --version")
    assert_match "magsafe-led-api", shell_output("#{bin}/magsafe-led-api --version")
    assert_match "magsafe-led-mcp", shell_output("#{bin}/magsafe-led-mcp --version")
  end
end
