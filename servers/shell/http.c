#include "http.h"
#include <libs/common/ctype.h>
#include <libs/common/print.h>
#include <libs/common/string.h>
#include <libs/user/ipc.h>
#include <libs/user/malloc.h>

static task_t tcpip_server;

static void send(int sock, const uint8_t *buf, size_t len) {
    struct message m;
    ASSERT(len < sizeof(m.tcpip_write.data));

    m.type = TCPIP_WRITE_MSG;
    m.tcpip_write.sock = sock;
    memcpy(m.tcpip_write.data, buf, len);
    m.tcpip_write.data_len = len;
    ASSERT_OK(ipc_call(tcpip_server, &m));
}

// 受信したデータを表示する。
static void received(const uint8_t *data, size_t len) {
    // 文字列として表示するために、終端文字の分だけ大きいバッファにコピーする
    char buf[sizeof(((struct message *) 0)->tcpip_read_reply.data) + 1];
    ASSERT(len < sizeof(buf));
    memcpy(buf, data, len);
    buf[len] = '\0';
    DBG("%s", buf);
}

// ソケットの受信バッファが空になるまでデータを読み出して表示する。
static void read_all(int sock) {
    while (true) {
        struct message m;
        m.type = TCPIP_READ_MSG;
        m.tcpip_read.sock = sock;
        ASSERT_OK(ipc_call(tcpip_server, &m));

        size_t len = m.tcpip_read_reply.data_len;
        if (len == 0) {
            break;
        }

        received(m.tcpip_read_reply.data, len);
    }
}

// "10.0.2.15" のようなIPv4アドレスの文字列を解析する。
static error_t parse_ipaddr(const char *str, uint32_t *ip_addr) {
    uint32_t addr = 0;
    const char *s = str;
    for (int i = 0; i < 4; i++) {
        // オクテット (0〜255の10進数) を読む
        if (!isdigit(*s)) {
            return ERR_INVALID_ARG;
        }

        int octet = 0;
        while (isdigit(*s)) {
            octet = octet * 10 + (*s - '0');
            if (octet > 255) {
                return ERR_INVALID_ARG;
            }
            s++;
        }

        addr = (addr << 8) | octet;

        // 最後のオクテット以外は '.' で区切られている
        if (i < 3) {
            if (*s != '.') {
                return ERR_INVALID_ARG;
            }
            s++;
        }
    }

    // 余計な文字が続いていたらエラー
    if (*s != '\0') {
        return ERR_INVALID_ARG;
    }

    *ip_addr = addr;
    return OK;
}

// URLのホスト名とパスの最大長 (終端文字を含む)
#define HOST_MAX 256
#define PATH_MAX 512

// "http://<ホスト>[:<ポート>][/<パス>]" の形式のURLを解析し、ホストのIPアドレス・
// ポート番号・ホスト名・パス (先頭の '/' を除く) を返す。
static error_t resolve_url(const char *url, uint32_t *ip_addr, uint16_t *port,
                           char *host, char *path) {
    const char *s = url;
    if (strstr(s, "http://") != s) {
        WARN("the url must start with http://");
        return ERR_INVALID_ARG;
    }
    s += 7;  // strlen("http://")

    // ホスト名またはIPアドレスを取り出す
    size_t host_len = 0;
    while (*s != '\0' && *s != ':' && *s != '/') {
        if (host_len >= HOST_MAX - 1) {
            WARN("too long hostname");
            return ERR_INVALID_ARG;
        }
        host[host_len++] = *s++;
    }
    host[host_len] = '\0';
    if (host_len == 0) {
        WARN("hostname is not given");
        return ERR_INVALID_ARG;
    }

    // ポート番号を取り出す (省略されていれば80)
    *port = 80;
    if (*s == ':') {
        s++;
        int port_num = 0;
        if (!isdigit(*s)) {
            WARN("invalid port number");
            return ERR_INVALID_ARG;
        }
        while (isdigit(*s)) {
            port_num = port_num * 10 + (*s - '0');
            if (port_num > 65535) {
                WARN("invalid port number");
                return ERR_INVALID_ARG;
            }
            s++;
        }
        if (port_num == 0) {
            WARN("invalid port number");
            return ERR_INVALID_ARG;
        }
        *port = port_num;
    }

    // パスを取り出す (先頭の '/' は除く。省略されていれば空文字列)
    if (*s == '/') {
        s++;
    } else if (*s != '\0') {
        WARN("invalid url: '%s'", url);
        return ERR_INVALID_ARG;
    }
    if (strlen(s) >= PATH_MAX) {
        WARN("too long path");
        return ERR_INVALID_ARG;
    }
    strcpy_safe(path, PATH_MAX, s);

    if (isdigit(*host)) {
        if (parse_ipaddr(host, ip_addr) != OK) {
            WARN("failed to parse an ip address: '%s'", host);
            return ERR_INVALID_ARG;
        }
    } else {
        struct message m;
        m.type = TCPIP_DNS_RESOLVE_MSG;
        strcpy_safe(m.tcpip_dns_resolve.hostname,
                    sizeof(m.tcpip_dns_resolve.hostname), host);
        error_t err = ipc_call(tcpip_server, &m);
        if (err != OK) {
            WARN("failed to resolve '%s': %s", host, err2str(err));
            return err;
        }

        *ip_addr = m.tcpip_dns_resolve_reply.addr;
    }

    return OK;
}

// バッファの *off の位置に文字列を追加する。収まらなければ false を返す。
static bool append_str(char *buf, size_t buf_len, size_t *off, const char *str) {
    size_t len = strlen(str);
    if (*off + len >= buf_len) {
        return false;
    }

    memcpy(&buf[*off], str, len);
    *off += len;
    buf[*off] = '\0';
    return true;
}

// バッファの *off の位置に符号なし整数を10進数で追加する。収まらなければ false を返す。
static bool append_uint(char *buf, size_t buf_len, size_t *off,
                        unsigned value) {
    char digits[16];
    int i = sizeof(digits) - 1;
    digits[i] = '\0';
    do {
        digits[--i] = '0' + (value % 10);
        value /= 10;
    } while (value > 0);

    return append_str(buf, buf_len, off, &digits[i]);
}

void http_get(const char *url) {
    tcpip_server = ipc_lookup("tcpip");

    uint32_t ip_addr;
    uint16_t port;
    char host[HOST_MAX];
    char path[PATH_MAX];
    if (resolve_url(url, &ip_addr, &port, host, path) != OK) {
        return;
    }

    // HTTPリクエストを組み立てる。多くのWebサーバはHostヘッダがないと正しいページを
    // 返さないので必ず付ける。ポート番号が80以外ならHostヘッダにも含める。
    char buf[1024];
    size_t off = 0;
    buf[0] = '\0';
    bool ok = append_str(buf, sizeof(buf), &off, "GET /")
              && append_str(buf, sizeof(buf), &off, path)
              && append_str(buf, sizeof(buf), &off, " HTTP/1.0\r\nHost: ")
              && append_str(buf, sizeof(buf), &off, host);
    if (ok && port != 80) {
        ok = append_str(buf, sizeof(buf), &off, ":")
             && append_uint(buf, sizeof(buf), &off, port);
    }
    ok = ok
         && append_str(buf, sizeof(buf), &off,
                       "\r\nConnection: close\r\n\r\n");
    if (!ok) {
        WARN("too long request");
        return;
    }

    struct message m;
    m.type = TCPIP_CONNECT_MSG;
    m.tcpip_connect.dst_addr = ip_addr;
    m.tcpip_connect.dst_port = port;
    ASSERT_OK(ipc_call(tcpip_server, &m));
    int sock = m.tcpip_connect_reply.sock;

    send(sock, (uint8_t *) buf, off);

    while (1) {
        error_t err = ipc_recv(IPC_ANY, &m);
        ASSERT_OK(err);

        switch (m.type) {
            case TCPIP_CLOSED_MSG: {
                // 残っているデータを全て読み出してからソケットを閉じる
                read_all(sock);

                m.type = TCPIP_CLOSE_MSG;
                m.tcpip_close.sock = sock;
                ipc_call(tcpip_server, &m);
                return;
            }
            case TCPIP_DATA_MSG: {
                // 1回の読み出しで受け取れるのは最大1024バイトなので、受信バッファが
                // 空になるまで読み出す。読み残すと受信ウィンドウが狭まり、通信相手が
                // 送信を止めてしまう。
                read_all(sock);
                break;
            }
            default:
                WARN("unknown message type: %s from %d", msgtype2str(m.type),
                     m.src);
        }
    }
}
