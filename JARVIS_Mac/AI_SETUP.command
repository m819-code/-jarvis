#!/bin/bash
set -euo pipefail
printf '\nJARVIS — 無料ローカルAIの準備\n\n'
if [[ "$(uname -s)" != Darwin ]]; then echo 'Mac専用です。'; exit 1; fi
ollama="$(command -v ollama || true)"
if [[ -z "$ollama" && -x /Applications/Ollama.app/Contents/Resources/ollama ]]; then ollama=/Applications/Ollama.app/Contents/Resources/ollama; fi
if [[ -z "$ollama" && -x "$HOME/Applications/Ollama.app/Contents/Resources/ollama" ]]; then ollama="$HOME/Applications/Ollama.app/Contents/Resources/ollama"; fi
if [[ -z "$ollama" ]]; then
  echo 'Ollamaが未インストールです。公式サイトを開きます。インストールして起動後、再度実行してください。'
  open https://ollama.com/download/mac
  read -r -p 'Enterで終了: ' || true
  exit 0
fi
if ! curl -fsS --max-time 2 http://127.0.0.1:11434/api/tags >/dev/null; then
  open -a Ollama || true
  for _ in {1..20}; do
    if curl -fsS --max-time 2 http://127.0.0.1:11434/api/tags >/dev/null; then break; fi
    sleep 1
  done
fi
if ! curl -fsS --max-time 3 http://127.0.0.1:11434/api/tags >/dev/null; then
  echo 'Ollamaが起動していません。Ollamaアプリを開いて、もう一度実行してください。'; exit 1
fi
echo '標準3Bモデルをダウンロードします（約1.9GB）。費用のかかるクラウドAPIは使いません。'
read -r -p 'ダウンロードを開始しますか？ [y/N]: ' yn
[[ "$yn" = y || "$yn" = Y ]] || exit 0
# Explicit local model and loopback service; no cloud model.
OLLAMA_HOST=127.0.0.1:11434 "$ollama" pull qwen2.5:3b
echo '準備完了。JARVISの「設定 → 接続テスト」を押してください。'
read -r -p 'Enterで終了: ' || true
