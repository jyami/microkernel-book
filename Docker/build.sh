#!/bin/bash
# HinaOS 開発環境のDockerイメージを作り、入ったパッケージのバージョン一覧を
# Docker/versions/<日時>.txt に保存する。
#
# 使い方 (どこから実行してもよい):
#   Docker/build.sh
#   IMAGE=hinaos-dev:test Docker/build.sh   # イメージ名を変える場合
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
image="${IMAGE:-hinaos-dev}"
versions_dir="$repo_root/Docker/versions"

# Dockerfileはファイルをコピーしないので、ビルドコンテキストは Docker/ だけで足りる
# (リポジトリ全体を渡すと build/ の大きなファイルまで送られてしまう)
docker build -t "$image" "$repo_root/Docker"

mkdir -p "$versions_dir"
out="$versions_dir/$(date +%Y%m%d-%H%M%S).txt"
{
    echo "image: $image"
    echo "image_id: $(docker image inspect -f '{{.Id}}' "$image")"
    docker run --rm "$image" cat /etc/hinaos-versions.txt
} > "$out"

echo "バージョン一覧を保存しました: ${out#"$repo_root"/}"
