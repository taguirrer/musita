#!/bin/bash
# Writes the Homebrew cask of a version, which is what `brew install` reads.
# On GitHub, .github/workflows/homebrew.yml runs it for each version that is published.
# Usage: scripts/make-cask.sh <version> <sha256 of its installer> > Casks/musita.rb
set -euo pipefail

[[ "${1:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "${2:-}" =~ ^[0-9a-f]{64}$ ]] || { echo "usage: scripts/make-cask.sh <version> <sha256>" >&2; exit 1; }

cat <<CASK
# Written by scripts/make-cask.sh in taguirrer/musita: changes made here are lost.
cask "musita" do
  version "$1"
  sha256 "$2"

  url "https://github.com/taguirrer/musita/releases/download/v#{version}/Musita-#{version}.dmg"
  name "Musita"
  desc "Voice dictation and meeting transcription that run entirely on-device"
  homepage "https://taguirrer.github.io/musita/"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Musita.app"

  uninstall quit: "io.github.taguirrer.musita"

  zap trash: [
    "~/Library/Application Support/Musita",
    "~/Library/Caches/io.github.taguirrer.musita",
    "~/Library/HTTPStorages/io.github.taguirrer.musita",
    "~/Library/Logs/Musita*.log*",
    "~/Library/Preferences/io.github.taguirrer.musita.plist",
  ]
end
CASK
