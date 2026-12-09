#!/usr/bin/env bash
# build.sh — 一次编出三件产物
#   build/ZJTKit.dylib   桌面版动态库（可 dlopen）
#   build/zjtool         命令行前端
#   .theos/obj/ZJTKit.dylib  iOS 注入版（需 Theos，缺失则跳过）
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build

SDK_MAC=$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || echo "")
if [ -z "$SDK_MAC" ]; then echo "[!] 未找到 macOS SDK（装 Xcode Command Line Tools）"; exit 1; fi

SRC="Sources/ZJTConfig.m Sources/ZJTFrame.m Sources/ZJTRolling.m Sources/ZJTDeviceManager.m"

echo "==> 编译 macOS dylib"
clang -dynamiclib -fobjc-arc -O2 -isysroot "$SDK_MAC" -I. \
      -Wno-deprecated-declarations \
      -framework Foundation -framework CoreBluetooth -framework CoreGraphics \
      -install_name @rpath/ZJTKit.dylib \
      $SRC -o build/ZJTKit.dylib

echo "==> 编译 zjtool"
clang -fobjc-arc -O2 -isysroot "$SDK_MAC" -I. \
      -Wno-deprecated-declarations \
      -framework Foundation -framework CoreBluetooth -framework CoreGraphics \
      $SRC Sources/ZJTCLI.m -o build/zjtool

echo "==> 产物"
ls -lh build/
nm -gU build/ZJTKit.dylib | grep -E "ZJT(Gate|Trigger|Connect|SendRaw|SetLogPath)" || true

if command -v make >/dev/null && [ -n "${THEOS:-}" ] && [ -d "$THEOS" ]; then
  echo "==> 编译 iOS 注入版"
  make DEBUG=0
  ls -lh .theos/obj/*/ZJTKit.dylib 2>/dev/null || true
else
  echo "[i] 跳过 iOS 构建：未设置 \$THEOS。可用 Docker："
  echo "    docker run -it --rm -v \"\$PWD\":/work -w /work ghcr.io/theos/theos:latest make DEBUG=0"
fi
