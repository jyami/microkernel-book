"""

HinaOSの自動テスト (pytest)

使い方:

    $ make test
    $ make test RELEASE=1
    $ make test CPUS=<プロセッサ数>

テストの書き方:

    - test_ で始まる関数を定義する。
    - run_hinaos関数を呼ぶとHinaOSを自動でビルド・起動し、指定されたスクリプトを実行する。
      成功するとログが入ったResultオブジェクトが返る。

"""
import http
import http.server
import os
import re
import threading
import pytest

def num_cpus():
    """QEMUFLAGS の -smp オプションから、テストで使うCPU数を返す。"""
    m = re.search(r"-smp\s+(\d+)", os.environ.get("QEMUFLAGS", ""))
    return int(m.group(1)) if m else 1

def test_hello_world(run_hinaos):
    r = run_hinaos("echo howdy")
    assert "howdy" in r.log

def test_start_hello(run_hinaos):
    r = run_hinaos("start hello; echo howdy")
    assert "Hello World!" in r.log
    assert "howdy" in r.log

def test_read_file(run_hinaos):
    r = run_hinaos("cat hello.txt")
    assert "Hello World from HinaFS" in r.log

def test_write_file(run_hinaos):
    r = run_hinaos("write lfg.txt LFG; cat lfg.txt; ls")
    assert '[FILE] "lfg.txt"' in r.log
    assert '[shell] LFG' in r.log

def test_ls(run_hinaos):
    r = run_hinaos("ls")
    assert "hello.txt" in r.log

def test_mkdir(run_hinaos):
    r = run_hinaos("mkdir new_dir; ls")
    assert '[DIR ] "new_dir"' in r.log

def test_hinavm(run_hinaos):
    r = run_hinaos("start hello_hinavm")
    assert "hinavm_server: pc=7: 123" in r.log
    assert "reply value: 42" in r.log

def test_crack(run_hinaos):
    # crackに成功するまでタイムアウトを伸ばしていく
    for i in range(1, 5):
        r = run_hinaos("start crack", timeout=2**i, ignore_timeout=True)
        if "exploited!" in r.log:
            break
    else:
        assert False, "all attempts failed"

def test_http(run_hinaos):
    class TeapotServer(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(418)
            self.end_headers()
            self.wfile.write("🫖".encode("utf-8"))
    httpd = http.server.HTTPServer(("127.0.0.1", 1234), TeapotServer)
    httpd_thread = threading.Thread(target=lambda: httpd.serve_forever(), daemon=True)
    httpd_thread.start()

    try:
        # QEMU (slirp) の host オプションで、ホスト (127.0.0.1) を 10.0.2.100 として
        # 見せる。guestfwd はサーバが接続を閉じてもゲストにFINを送らないため使わない。
        r = run_hinaos("http http://10.0.2.100:1234/teapot",
            qemu_net0_options=["host=10.0.2.100"])
        assert "🫖" in r.log
    finally:
        httpd.shutdown()
        httpd.server_close()
        httpd_thread.join()

class HttpTestServer:
    """
    ホスト側で動かすテスト用HTTPサーバ。空いているポートで待ち受け、受け取った
    リクエストのパスとヘッダを requests に記録する。handler(request_handler) で
    (ステータスコード, ボディ) を返す。
    """
    def __init__(self, handler):
        requests = self.requests = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append({"path": self.path, "headers": dict(self.headers)})
                status, body = handler(self)
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.httpd = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *args):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join()

def test_http_ipaddr(run_hinaos):
    # IPアドレスの4つのオクテットを全て正しく解釈できるか。QEMU (slirp) の host
    # オプションで、ホスト (127.0.0.1) を3つ目と4つ目のオクテットが異なる 10.0.2.101 と
    # して見せる。4つ目を読み違えると、どこにも繋がらない 10.0.2.2 に接続してしまう。
    with HttpTestServer(lambda req: (200, b"ipaddr-ok")) as server:
        r = run_hinaos(f"http http://10.0.2.101:{server.port}/ipaddr",
            qemu_net0_options=["host=10.0.2.101"])
    assert "ipaddr-ok" in r.log
    assert [req["path"] for req in server.requests] == ["/ipaddr"]

def test_http_host_header(run_hinaos):
    # HTTPリクエストにHostヘッダが付いているか。多くのWebサーバはHostヘッダがないと
    # 正しいページを返さない。10.0.2.2 はQEMUのゲートウェイで、ホストの127.0.0.1に
    # 接続される。
    def handler(req):
        if req.headers.get("Host") == f"10.0.2.2:{server.port}":
            return 200, b"host-ok"
        return 400, b"host-missing"

    with HttpTestServer(handler) as server:
        r = run_hinaos(f"http http://10.0.2.2:{server.port}/host")
    assert "host-ok" in r.log
    assert server.requests[0]["headers"].get("Host") == f"10.0.2.2:{server.port}"

# 複数CPUでは、大量のデータを受信するとネットワークの送受信が止まることがある
# (https://github.com/jyami/microkernel-book/issues/5)。直るまでskipする。
@pytest.mark.skipif(num_cpus() > 1, reason="network stalls with multiple CPUs (issue #5)")
def test_http_large_response(run_hinaos):
    # 受信ウィンドウ (8192バイト) より大きい応答を最後まで受信できるか。受信データに
    # ACKを返さないと、通信相手はウィンドウが空くのを待ち続けて止まってしまう。
    line = b"0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopq\n"
    body = line * 512 + b"END-OF-LARGE-RESPONSE\n"  # 約32KiB
    with HttpTestServer(lambda req: (200, body)) as server:
        r = run_hinaos(f"http http://10.0.2.2:{server.port}/large")
    assert "END-OF-LARGE-RESPONSE" in r.log
