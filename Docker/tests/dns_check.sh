#!/bin/bash
# HinaOSのDNSクライアントを、偽DNSサーバを使って検証する。ホストのDNSサーバや
# インターネット接続に依存せずに、次のケースを確認できる。
#
#   ok          RDフラグ付きで問い合わせ、名前解決してHTTPで接続できる
#   nxdomain    NXDOMAIN (存在しない) で、エラーを表示して戻る (固まらない)
#   refused     REFUSED (拒否) で、エラーを表示して戻る
#   noanswer    回答が0件の応答で、エラーを表示して戻る
#   timeout     応答がないとき、再送したうえでエラーを表示して戻る
#   rd-flag     全ての問い合わせにRDフラグ (再帰的な解決を要求) が立っている
#   retransmit  応答がないとき、2回再送する (合計3回問い合わせる)
#
# 使い方:
#   Docker/tests/dns_check.sh [HinaOSのソースのフォルダ]
#
#   フォルダを省略するとこのリポジトリを使う。別のブランチを検証するときは、
#   git worktree などで取り出したフォルダを指定する。例:
#     git worktree add /tmp/hinaos-main main
#     Docker/tests/dns_check.sh /tmp/hinaos-main
#
#   IMAGE=hinaos-dev:test Docker/tests/dns_check.sh   # イメージ名を変える場合
#
# 結果は標準出力に表示する。各ケースのログは <HinaOSのフォルダ>/build/dns_check/ に残る。
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
hinaos_dir="$(cd "${1:-$repo_root}" && pwd)"
image="${IMAGE:-hinaos-dev}"

if [ ! -f "$hinaos_dir/Makefile" ]; then
    echo "HinaOSのソースが見つかりません: $hinaos_dir" >&2
    exit 1
fi

echo "検証するHinaOS: $hinaos_dir"

# --dns 127.0.0.1: コンテナのDNSサーバをコンテナ内の偽DNSサーバにする
#   (Dockerが "Localhost DNS may fail" という警告を出すが、ここでは意図どおりなので消す)
# --sysctl: 一般ユーザーでも53番ポートで待ち受けられるようにする
docker run --rm \
    --dns 127.0.0.1 \
    --sysctl net.ipv4.ip_unprivileged_port_start=53 \
    --user "$(id -u):$(id -g)" \
    -v "$hinaos_dir":/work \
    -v "$script_dir":/dns_check:ro \
    -w /work \
    "$image" /dns_check/dns_check_inner.sh \
    2> >(grep -v 'Localhost DNS' >&2)
