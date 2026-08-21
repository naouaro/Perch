# Homebrew cask for Perch.
#
# This file lives in the main repo as the template; it is SERVED from a tap
# repository so people can install with:
#
#   brew install --cask <your-github-username>/tap/perch
#
# One-time setup (after your first GitHub release with a Perch.dmg attached):
#   1. Create a repo named  homebrew-tap  under your GitHub account.
#   2. Copy this file into it at  Casks/perch.rb.
#   3. Fill in `version` and `sha256` (release.sh prints the sha256, or run
#      `shasum -a 256 Perch.dmg`).
#
# Each release afterwards: bump `version`, update `sha256`, push. (This can be
# a 5-line GitHub Action later; do it by hand for the first few releases.)

cask "perch" do
  version "0.1.0"
  sha256 "dc2895f04bccd3d619e277c322045bae34f4eb95e81af4a45fc49212b5bd6f00"

  url "https://github.com/naouaro/Perch/releases/download/v#{version}/Perch.dmg"
  name "Perch"
  desc "Floating panel that reads your Slack and tells you who's waiting on you"
  homepage "https://github.com/naouaro/Perch"

  depends_on macos: :sonoma

  app "Perch.app"

  # Optional integrations Perch can use if present (not required to run):
  #   claude    — analysis billed to a Claude subscription instead of API credits
  #   unixodbc  — MS SQL Server mirroring
  caveats <<~EOS
    First launch opens a setup wizard (~5 minutes, no code).

    Optional extras Perch will detect automatically if installed:
      brew install --cask claude-code   # use your Claude subscription
      brew install unixodbc microsoft/mssql-release/msodbcsql18   # SQL mirror

    Perch reads Slack with your own token — the wizard creates the Slack app
    for you. Nothing is sent anywhere except Slack, Google, and Claude — plus
    your own SQL Server if you enable the optional mirror.
  EOS

  zap trash: [
    "~/Library/Application Support/default.store*",
    "~/Documents/Perch-Transcripts",
  ]
end
