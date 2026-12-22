#!/bin/bash
set -e
APP="$(cd "$(dirname "$0")" && pwd)"
SDK="${SDK:-$HOME/sdks/ios/iPhoneOS16.5.sdk}"
# 走 CommandLineTools 的 clang：/usr/bin/clang 会卡在 Xcode 许可协议上
CLANG="${CLANG:-/Library/Developer/CommandLineTools/usr/bin/clang}"
[ -x "$CLANG" ] || CLANG=/usr/bin/clang
OUT="$APP/build"

# 版本号取自 src/main.m 的 kAppVersion，提交信息写成「版本: 摘要」
VER="$(grep -m1 'kAppVersion' "$APP/src/main.m" | sed -E 's/.*@"([^"]+)".*/\1/')"
[ -z "$VER" ] && VER="unknown"
SUMMARY="${MSG:-build $(date '+%m-%d %H:%M:%S')}"

if [ -d "$APP/.git" ]; then
  cd "$APP"
  if [ -n "$(git status --porcelain)" ]; then
    git add -A
    git commit -q -m "$VER: $SUMMARY" || true
  fi
fi
unset MSG

rm -rf "$OUT"
mkdir -p "$OUT/Payload/JsbHelper.app"
cd "$APP"
rm -rf obj; mkdir -p obj
for f in src/*.m; do
  "$CLANG" -target arm64-apple-ios15.0 -isysroot "$SDK" -fobjc-arc -Os -w -flto \
        -I src -c "$f" -o "obj/$(basename "$f" .m).o"
done
"$CLANG" -target arm64-apple-ios15.0 -isysroot "$SDK" obj/*.o \
      -framework UIKit -framework Foundation -framework Security -framework CoreGraphics -framework QuartzCore -framework LocalAuthentication -framework WebKit -framework UserNotifications -framework BackgroundTasks -framework Photos -framework PhotosUI \
      -Wl,-platform_version,ios,15.0,26.0 -Wl,-dead_strip \
      -o "$OUT/Payload/JsbHelper.app/JsbHelper"
# 去掉调试段与局部符号：体积约省 20%
strip -x -S "$OUT/Payload/JsbHelper.app/JsbHelper"
cp Info.plist "$OUT/Payload/JsbHelper.app/Info.plist"
printf 'APPL????' > "$OUT/Payload/JsbHelper.app/PkgInfo"
cp Resources/icons/icon120_alpha.png "$OUT/Payload/JsbHelper.app/AppIcon60x60@2x.png"
cp Resources/icons/icon180_alpha.png "$OUT/Payload/JsbHelper.app/AppIcon60x60@3x.png"
cp Resources/icons/logo256.png "$OUT/Payload/JsbHelper.app/logo256.png"
cd "$OUT"
rm -f "$APP/记事本助手.ipa"
zip -qry -9 "$APP/记事本助手.ipa" Payload
echo "=== built"
ls -l "$APP/记事本助手.ipa"