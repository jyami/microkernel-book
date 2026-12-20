#!/bin/bash
# `Docker/run.sh make run GDBSERVER=1` で動いているコンテナに入り、GDBを起動して
# HinaOS (QEMU) に接続する。
#
# QEMUはコンテナの中の 127.0.0.1:7777 でGDBの接続を待つので、別のコンテナからは
# 接続できない。そのため docker exec で同じコンテナに入ってGDBを起動する。
#
# 使い方 (どこから実行してもよい):
#   端末1: Docker/run.sh make run GDBSERVER=1
#   端末2: Docker/gdb.sh                  # 動いているコンテナが1つのとき
#          Docker/gdb.sh <コンテナID>      # 複数動いているときは指定する
#   IMAGE=hinaos-dev:test Docker/gdb.sh   # イメージ名を変える場合
set -euo pipefail

image="${IMAGE:-hinaos-dev}"

if [ $# -ge 1 ]; then
    container="$1"
else
    mapfile -t containers < <(docker ps -q --filter "ancestor=$image")
    case ${#containers[@]} in
        0)
            echo "$image のコンテナが動いていません。" >&2
            echo "先に別の端末で次を実行してください: Docker/run.sh make run GDBSERVER=1" >&2
            exit 1
            ;;
        1)
            container="${containers[0]}"
            ;;
        *)
            echo "$image のコンテナが複数動いています。どれに接続するか指定してください:" >&2
            docker ps --filter "ancestor=$image" --format '  {{.ID}}  {{.Command}}  ({{.RunningFor}})' >&2
            echo "例: Docker/gdb.sh ${containers[0]}" >&2
            exit 1
            ;;
    esac
fi

# 端末から実行したときだけ -t を付ける (パイプでGDBのコマンドを渡しても動くように)
tty_opts=(-i)
if [ -t 0 ] && [ -t 1 ]; then
    tty_opts+=(-t)
fi

# イメージに入っているGDBは gdb-multiarch (Makefileの標準は riscv64-unknown-elf-gdb)
exec docker exec "${tty_opts[@]}" \
    --user "$(id -u):$(id -g)" \
    -w /work \
    "$container" make gdb GDB=gdb-multiarch
