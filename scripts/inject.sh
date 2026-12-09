#!/usr/bin/env bash
# inject.sh — 把 ZJTKit.dylib 注入目标 ipa，输出可直接安装的包
#   用法: ./scripts/inject.sh <输入.ipa> <ZJTKit.dylib> <输出.ipa>
set -euo pipefail

IN="${1:?输入 ipa}"
DYLIB="${2:?dylib 路径}"
OUT="${3:-out-injected.ipa}"
WORK="$(mktemp -d)"

echo "==> 解包"
unzip -q "$IN" -d "$WORK"
APP="$(ls -d "$WORK"/Payload/*.app | head -1)"
BIN="$APP/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"
echo "    app=$APP"
echo "    bin=$BIN"

echo "==> 拷贝 dylib"
cp "$DYLIB" "$APP/"

echo "==> 加 load command"
if command -v insert_dylib >/dev/null; then
  insert_dylib --inplace --strip-codesig --all-yes @executable_path/$(basename "$DYLIB") "$BIN"
elif command -v optool >/dev/null; then
  optool install -c load -p "@executable_path/$(basename "$DYLIB")" -t "$BIN"
else
  echo "[!] 缺 insert_dylib / optool：brew install insert_dylib 或 brew install optool"; exit 1
fi

echo "==> 补蓝牙权限描述（宿主没有会被系统直接拒绝）"
/usr/libexec/PlistBuddy -c "Add :NSBluetoothAlwaysUsageDescription string '本地闸机调试'" "$APP/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSBluetoothPeripheralUsageDescription string '本地闸机调试'" "$APP/Info.plist" 2>/dev/null || true

echo "==> 重签名（ad-hoc）"
codesign -f -s - --deep --preserve-metadata=entitlements,identifier "$APP" || \
codesign -f -s - --deep "$APP"

echo "==> 打包 → $OUT"
( cd "$WORK" && zip -qr "$OLDPWD/$OUT" Payload )
rm -rf "$WORK"
ls -lh "$OUT"
echo "完成。安装后启动 App，左上角会出现红色「开闸 ZJT」悬浮球：单击看帧，长按直接开闸。"
