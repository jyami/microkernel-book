#!/bin/bash
# dns_check.sh からコンテナ内で実行される。偽DNSサーバとHTTPサーバを起動し、
# ケースごとにHinaOSを起動して http コマンドの結果を確認する。
#
# コンテナのDNSサーバは 127.0.0.1 に設定されている (docker run --dns 127.0.0.1)。
# QEMU (slirp) はゲストのDNSの問い合わせをコンテナのDNSサーバに転送するので、
# HinaOSの問い合わせはこの偽DNSサーバに届く。
set -uo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
out_dir="build/dns_check"
dns_log="$out_dir/fake_dns.log"
http_port=18080
case_timeout=40

mkdir -p "$out_dir"
rm -f "$out_dir"/*.log

# 偽DNSサーバ
python3 "$script_dir/fake_dns.py" 127.0.0.1 53 "$dns_log" &
dns_pid=$!

# 名前解決に成功したときに接続するHTTPサーバ (QEMUから 10.0.2.2:18080 で見える)
python3 - "$http_port" <<'EOF' &
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"dns-ok\n"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
EOF
http_pid=$!
trap 'kill $dns_pid $http_pid 2>/dev/null' EXIT
sleep 0.5

echo "HinaOSをビルドしています..."
if ! make -s build > "$out_dir/build.log" 2>&1; then
    echo "ビルドに失敗しました: $out_dir/build.log"
    exit 1
fi

failed=0

# ケースを1つ実行する。
#   $1: ケース名  $2: http コマンドに渡すURL  $3: 期待する出力 (grep -E の正規表現)
run_case() {
    local name=$1 url=$2 expect=$3
    local log="$out_dir/$name.log"
    local start end elapsed

    start=$(date +%s)
    timeout "$case_timeout" make -s run AUTORUN="http $url; echo CASE-DONE; shutdown" \
        < /dev/null 2>&1 | sed 's/\x1b\[[0-9;]*m//g' > "$log"
    end=$(date +%s)
    elapsed=$((end - start))

    local result="PASS" reason=""
    # shellの "running autorun script: ..." の行にも CASE-DONE が含まれるので、
    # echo の出力 (行頭の CASE-DONE) だけを見る
    if ! grep -qE "^CASE-DONE" "$log"; then
        result="FAIL"
        reason="httpコマンドが${case_timeout}秒以内に終わらなかった (固まった)"
    elif ! grep -qE "$expect" "$log"; then
        result="FAIL"
        reason="期待した出力がない: $expect"
    fi

    printf "%-4s  %-14s  %3d秒  %s\n" "$result" "$name" "$elapsed" "$reason"
    [ "$result" = "PASS" ] || failed=1
}

# 偽DNSサーバが受け取った、指定したホスト名の問い合わせの数
count_queries() {
    grep -c "\"name\": \"$1\"" "$dns_log" 2>/dev/null || true
}

echo
echo "結果  ケース          時間  備考"
run_case ok       "http://ok.test:$http_port/dns" "dns-ok"
run_case nxdomain "http://nx.test/"               "failed to resolve 'nx.test'"
run_case refused  "http://refused.test/"          "failed to resolve 'refused.test'"
run_case noanswer "http://noanswer.test/"         "failed to resolve 'noanswer.test'"
run_case timeout  "http://timeout.test/"          "failed to resolve 'timeout.test'"

# 問い合わせにRDフラグが立っているか (立っていないと偽DNSサーバは全てREFUSEDを返す)
if grep -q '"rd": false' "$dns_log"; then
    printf "%-4s  %-14s  %5s  %s\n" "FAIL" "rd-flag" "-" "RDフラグが立っていない問い合わせがある"
    failed=1
else
    printf "%-4s  %-14s  %5s  %s\n" "PASS" "rd-flag" "-" ""
fi

# 応答がないときに再送しているか (最初の問い合わせ + 再送2回 = 3回)
n=$(count_queries timeout.test)
if [ "$n" -eq 3 ]; then
    printf "%-4s  %-14s  %5s  %s\n" "PASS" "retransmit" "-" "timeout.test への問い合わせ: ${n}回"
else
    printf "%-4s  %-14s  %5s  %s\n" "FAIL" "retransmit" "-" "timeout.test への問い合わせ: ${n}回 (期待: 3回)"
    failed=1
fi

echo
echo "ログ: $out_dir/"
if [ "$failed" -ne 0 ]; then
    echo "失敗したケースがあります。"
    exit 1
fi
echo "すべて成功しました。"
