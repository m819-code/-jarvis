#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
printf '\nJARVIS — MAC CORE / インストール\n\n'
if [[ "$(uname -s)" != Darwin ]]; then echo 'Mac専用です。'; exit 1; fi
major="$(sw_vers -productVersion | cut -d. -f1)"
if (( major < 13 )); then echo 'macOS 13 Ventura以降が必要です。'; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  echo '無料のApple Command Line Toolsをインストールします。完了後、このファイルをもう一度開いてください。'
  xcode-select --install || true
  read -r -p 'Enterで終了します: ' || true
  exit 0
fi
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
app="$build/JARVIS.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
printf 'Mac専用アプリをビルドしています。しばらくお待ちください。\n'
if ! xcrun swiftc -swift-version 5 -parse-as-library -O -target "$(uname -m)-apple-macosx13.0" -sdk "$(xcrun --sdk macosx --show-sdk-path)" Sources/*.swift -o "$app/Contents/MacOS/JARVIS"; then
  echo 'ビルドに失敗しました。上のエラーをJARVISに送ってください。'
  read -r -p 'Enterで終了: ' || true
  exit 1
fi
codesign --force --sign - "$app"
codesign --verify "$app"
mkdir -p "$HOME/Applications"
dest="$HOME/Applications/JARVIS.app"
if [[ -e "$dest" ]]; then
  echo "既存アプリ: $dest"
  read -r -p '更新しますか？ [y/N]: ' yn
  [[ "$yn" = y || "$yn" = Y ]] || exit 0
  backup="$HOME/Applications/JARVIS-Backup-$(date +%Y%m%d-%H%M%S).app"
  mv "$dest" "$backup"
  echo "旧版をバックアップしました: $backup"
fi
ditto "$app" "$dest"
echo "インストール完了：$dest"
open "$dest"
