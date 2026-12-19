#!/usr/bin/env python3
"""
DNSの検証用の偽DNSサーバ。ホスト名ごとに決まった応答を返し、受け取った
問い合わせを1行1件のJSONで記録する。

使い方:
    fake_dns.py <待ち受けるアドレス> <ポート> <ログファイル>

ホスト名ごとの応答:
    ok.test        Aレコード 10.0.2.2 (QEMUから見たホスト) を返す
    nx.test        NXDOMAIN (存在しない) を返す
    refused.test   REFUSED (拒否) を返す
    noanswer.test  エラーなしだが回答 (Aレコード) が0件の応答を返す
    timeout.test   応答しない
    その他         NXDOMAIN を返す

RDフラグ (再帰的な解決を要求) が立っていない問い合わせには、ホスト名に関係なく
REFUSED を返す。家庭用ルータなどのDNSキャッシュサーバの振る舞いを真似ている。
"""
import json
import socket
import struct
import sys

FLAG_QR = 0x8000  # 応答
FLAG_RD = 0x0100  # 再帰的な解決を要求
FLAG_RA = 0x0080  # 再帰的な解決が可能

RCODE_NOERROR = 0
RCODE_NXDOMAIN = 3
RCODE_REFUSED = 5

QTYPE_A = 1
QCLASS_IN = 1

OK_ADDR = "10.0.2.2"


def parse_query(data):
    """DNSの問い合わせを解析し、(ID, フラグ, ホスト名, 質問セクションの終わり) を返す。"""
    query_id, flags = struct.unpack(">HH", data[:4])
    labels = []
    offset = 12
    while True:
        length = data[offset]
        offset += 1
        if length == 0:
            break
        labels.append(data[offset:offset + length].decode("ascii", errors="replace"))
        offset += length
    offset += 4  # QTYPE と QCLASS
    return query_id, flags, ".".join(labels).lower(), offset


def build_response(data, query_id, flags, question_end, rcode, addrs):
    """問い合わせに対する応答を組み立てる。"""
    resp_flags = FLAG_QR | (flags & FLAG_RD) | FLAG_RA | rcode
    header = struct.pack(">HHHHHH", query_id, resp_flags, 1, len(addrs), 0, 0)
    answers = b""
    for addr in addrs:
        # NAMEは質問セクションのホスト名 (オフセット12) を指す圧縮ポインタ
        answers += struct.pack(">HHHIH", 0xc00c, QTYPE_A, QCLASS_IN, 60, 4)
        answers += socket.inet_aton(addr)
    return header + data[12:question_end] + answers


def decide(name, flags):
    """ホスト名とフラグから (応答コード, Aレコードのリスト) を決める。応答しないなら None。"""
    if not flags & FLAG_RD:
        return RCODE_REFUSED, []
    if name == "ok.test":
        return RCODE_NOERROR, [OK_ADDR]
    if name == "refused.test":
        return RCODE_REFUSED, []
    if name == "noanswer.test":
        return RCODE_NOERROR, []
    if name == "timeout.test":
        return None
    return RCODE_NXDOMAIN, []


def main():
    host, port, log_path = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((host, port))
    with open(log_path, "a", buffering=1) as log:
        while True:
            data, addr = sock.recvfrom(512)
            try:
                query_id, flags, name, question_end = parse_query(data)
            except (IndexError, struct.error):
                continue

            decision = decide(name, flags)
            log.write(json.dumps({
                "name": name,
                "rd": bool(flags & FLAG_RD),
                "rcode": None if decision is None else decision[0],
            }) + "\n")
            if decision is None:
                continue

            rcode, addrs = decision
            sock.sendto(build_response(data, query_id, flags, question_end, rcode, addrs), addr)


if __name__ == "__main__":
    main()
