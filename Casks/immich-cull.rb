cask "immich-cull" do
  version "1.5.0"
  sha256 "72f0c7e44f4b89c588de4d9d86ab4fef3ad213ea23559f2a336f81efd99ed180"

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
