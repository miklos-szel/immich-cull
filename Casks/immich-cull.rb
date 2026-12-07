cask "immich-cull" do
  version "1.4.0"
  sha256 "827d3d3bb6b35bec39e0092cd47739ab1a34e1795636910acce9c5917c97b414"

  url "https://github.com/miklos-szel/immich-cull/releases/download/v#{version}/ImmichCull-#{version}.dmg"
  name "immich-cull"
  desc "Keyboard-first native client for culling photos and videos on Immich"
  homepage "https://github.com/miklos-szel/immich-cull"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "ImmichCullMac.app"

  zap trash: [
    "~/Library/Containers/com.local.ImmichCullMac",
    "~/Library/Preferences/com.local.ImmichCullMac.plist",
  ]

  caveats <<~EOS
    #{token} is development-signed and not notarized.
    If macOS blocks the first launch, right-click ImmichCullMac.app in /Applications and choose Open, or run:
      xattr -dr com.apple.quarantine /Applications/ImmichCullMac.app
  EOS
end
