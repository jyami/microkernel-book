# HinaOS 開発環境
#
# ビルド (バージョン一覧を Docker/versions/ に保存する):
#   Docker/build.sh
#
# 実行 (リポジトリのルートで実行):
#   docker run --rm -it --user $(id -u):$(id -g) -v $PWD:/work hinaos-dev make -j$(nproc) run
FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive

# バージョンの固定方針は Docker/docs/adr/0001-docker-package-versions.md を参照

# LLVMツールチェーンのメジャーバージョン
# 番号付きパッケージのコマンド名 (clang-21 など) に合わせて、Makefile の LLVM_SUFFIX を設定する
ARG LLVM_VERSION=21
ENV LLVM_SUFFIX=-${LLVM_VERSION}

# Ubuntu 26.04 では qemu-system-riscv32 は qemu-system-riscv パッケージに入っている
RUN apt-get update && apt-get install -y --no-install-recommends \
        llvm-${LLVM_VERSION} clang-${LLVM_VERSION} lld-${LLVM_VERSION} \
        qemu-system-riscv \
        gdb-multiarch \
        python3 python3-pip \
        make git ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Pythonパッケージ (PEP 668 のためシステムに直接インストールする)
# tools/requirements.txt と同じパッケージを、バージョンを固定して入れる
RUN pip3 install --no-cache-dir --break-system-packages \
        jinja2==3.1.6 \
        lark==1.3.1 \
        colorama==0.4.6 \
        pytest==9.2.0 \
        pytest-flakefinder==1.1.0

# 必要なコマンドがそろっているか確認し、インストールしたパッケージのバージョンを記録する
RUN set -e; \
    for cmd in clang${LLVM_SUFFIX} ld.lld${LLVM_SUFFIX} llvm-objcopy${LLVM_SUFFIX} \
               llvm-addr2line${LLVM_SUFFIX} llvm-nm${LLVM_SUFFIX} \
               qemu-system-riscv32 gdb-multiarch python3 make git; do \
        command -v "$cmd" > /dev/null || { echo "コマンドが見つかりません: $cmd" >&2; exit 1; }; \
    done; \
    { \
        echo "# HinaOS 開発環境のバージョン一覧"; \
        echo "built_at: $(date -u +%Y-%m-%dT%H:%M:%SZ)"; \
        echo "base: $(. /etc/os-release && echo "$PRETTY_NAME")"; \
        echo; echo "## apt"; \
        dpkg-query -W -f='${db:Status-Abbrev} ${Package}=${Version}\n' \
            llvm clang lld 'llvm-[0-9]*' 'clang-[0-9]*' 'lld-[0-9]*' \
            qemu-system-riscv gdb-multiarch python3 'python3.[0-9]*' python3-pip \
            make git ca-certificates 2>/dev/null \
            | awk '$1 == "ii" { print $2 }' | sort; \
        echo; echo "## pip"; \
        pip3 freeze; \
        echo; echo "## tools"; \
        clang${LLVM_SUFFIX} --version | head -n 1; \
        ld.lld${LLVM_SUFFIX} --version; \
        qemu-system-riscv32 --version | head -n 1; \
        gdb-multiarch --version | head -n 1; \
        python3 --version; \
        make --version | head -n 1; \
        git --version; \
    } > /etc/hinaos-versions.txt

WORKDIR /work
CMD ["bash"]
