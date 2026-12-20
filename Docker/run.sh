#!/bin/bash
# HinaOS 開発環境のDockerコンテナでコマンドを実行する。
# リポジトリのルートを /work にマウントするので、どのフォルダから実行してもよい。
#
# 使い方:
#   Docker/run.sh                    # コンテナ内のシェル (bash) に入る
#   Docker/run.sh make run           # HinaOSをビルドしてQEMUで実行する (終了は Ctrl-a → x)
#   Docker/run.sh make run CPUS=4    # 4コアで実行する
#   Docker/run.sh make test          # テストを実行する
#   IMAGE=hinaos-dev:test Docker/run.sh make run   # イメージ名を変える場合
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
image="${IMAGE:-hinaos-dev}"

# 端末から実行したときだけ -t を付ける (パイプやCIでも動くように)
tty_opts=(-i)
if [ -t 0 ] && [ -t 1 ]; then
    tty_opts+=(-t)
fi

exec docker run --rm "${tty_opts[@]}" \
    --user "$(id -u):$(id -g)" \
    -v "$repo_root":/work \
    -w /work \
    "$image" "$@"
