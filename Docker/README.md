# HinaOS 開発環境 (Docker)

HinaOSのビルド・実行・テスト・デバッグに必要なツールを入れたDockerイメージと、それを使うためのスクリプトです。ホストに入れる必要があるのはDockerだけです。

| ファイル | 役割 |
|---|---|
| `Dockerfile` | Ubuntu 26.04 に LLVM 21、QEMU（riscv32）、gdb-multiarch、Python のパッケージを入れる |
| `build.sh` | イメージ `hinaos-dev` を作り、入ったパッケージのバージョンを `versions/` に保存する |
| `run.sh` | リポジトリを `/work` にマウントし、コンテナの中でコマンドを実行する |
| `gdb.sh` | `run.sh make run GDBSERVER=1` で動いているコンテナに入り、GDBで接続する |
| `tests/` | 偽DNSサーバーを使うDNSクライアントの検証スクリプト |
| `docs/adr/` | 設計の判断の記録（ADR） |
| `versions/` | `build.sh` で記録したパッケージのバージョン |

## イメージを作る

```
Docker/build.sh
```

イメージ名を変えるときは `IMAGE=hinaos-dev:test Docker/build.sh` のようにします（`run.sh`、`gdb.sh`、`tests/dns_check.sh` も同じ `IMAGE` を使います）。

パッケージのバージョンをどう固定しているかは [docs/adr/0001-docker-package-versions.md](docs/adr/0001-docker-package-versions.md) を参照してください。LLVMのコマンドは `clang-21` のように番号付きなので、イメージの中では `LLVM_SUFFIX=-21` を設定しています。

## ビルド・実行・テスト

`run.sh` は、どのフォルダから実行してもリポジトリのルートを `/work` にマウントし、自分のユーザーID・グループIDでコマンドを実行します。作られるファイルの持ち主は自分になります。

```
Docker/run.sh make build                # ビルド
Docker/run.sh make run                  # QEMUで起動する（終了は Ctrl-a → x）
Docker/run.sh make run CPUS=4           # 4コアで起動する
Docker/run.sh make test                 # テスト
Docker/run.sh make test CPUS=4 RELEASE=1
Docker/run.sh                           # コンテナの中の bash に入る
```

起動したときに実行するシェルのコマンドは `AUTORUN` で指定できます。

```
Docker/run.sh make run AUTORUN="start hello; shutdown"
```

### デバッグ版とリリース版の切り替え

デバッグ版とリリース版（`RELEASE=1`）は同じ `build/` を使います。`make clean` をしなくても、`RELEASE=1` を付けたり外したりするだけで切り替えられます。

Makefile はビルドの設定（`RELEASE` や `AUTORUN` など）を `build/consts.mk` に記録しています。設定が前回と変わると、`update detected in build settings; rebuilding from scratch...` と表示して、Cファイルをすべてコンパイルし直します。

```
Docker/run.sh make test RELEASE=1   # リリース版に作り直してからテストする
Docker/run.sh make test             # デバッグ版に作り直してからテストする
```

CPUの数（`CPUS`）はビルドに関係しないので、変えても作り直しは起きません。

## GDBでデバッグする

GDBの使い方（コマンドやシンボル名の付け方）は、リポジトリ直下の [DEBUG.md](../DEBUG.md) を参照してください。ここでは、Docker環境で必要な手順だけを書きます。

端末1で、QEMUをGDBの接続待ちで起動します（GDBが接続して `c` を実行するまで、HinaOSは動き出しません）。

```
Docker/run.sh make run GDBSERVER=1
```

端末2で、GDBを起動します。

```
Docker/gdb.sh
```

GDBでの操作の例です。

```
(gdb) b kernel.kernel_main     # カーネルの kernel_main 関数で止める
(gdb) c                        # 実行を続ける
(gdb) bt                       # 呼び出し履歴を表示する
(gdb) q                        # GDBを終了する
```

- シンボル名には `kernel.` や `<サーバ名>.` が前に付きます（詳しくは DEBUG.md）。
- `hinaos-dev` のコンテナが複数動いているとき（テストを同時に動かしているときなど）は、`gdb.sh` がコンテナの一覧を表示します。端末1のコンテナのIDを `Docker/gdb.sh <コンテナID>` のように指定してください。
- 変数や行の対応が分かりやすいので、デバッグ版（`RELEASE` なし）でビルドしたものを使うのがおすすめです。
- GDBの履歴はリポジトリ直下の `.gdb_history` に保存されます（`.gitignore` 済み）。

`gdb.sh` がしていること: `make run GDBSERVER=1` で起動したQEMUは、**コンテナの中の** `127.0.0.1:7777` でGDBの接続を待ちます。別のコンテナからは接続できないので、`docker exec` で同じコンテナに入り、`make gdb GDB=gdb-multiarch` を実行します（イメージに入っているGDBは `gdb-multiarch` です）。

## DNSの検証

`tests/dns_check.sh` は、コンテナの中に偽のDNSサーバーを立てて、HinaOSのDNSクライアントの動きを確かめます。`docker run --dns 127.0.0.1` でコンテナのDNSを差し替えるので、ホストのDNSやインターネットには依存しません。

```
Docker/tests/dns_check.sh                 # このリポジトリを検証する
Docker/tests/dns_check.sh /tmp/hinaos-main  # 別のフォルダ（git worktree など）を検証する
```

| ケース | 確かめること |
|---|---|
| ok | 名前解決して、HTTPで接続できる |
| nxdomain / refused / noanswer | エラーを表示して戻る（固まらない） |
| timeout | 応答がないとき、再送したうえでエラーを表示して戻る |
| rd-flag | すべての問い合わせにRDフラグが立っている |
| retransmit | 応答がないとき、合計3回問い合わせる |

1つでも失敗すると終了コードが1になります。各ケースのログは `<検証したフォルダ>/build/dns_check/` に残ります。1回の実行に1分ほどかかります。
