#!/bin/bash
# 构建 JjopooPet 并打包成 .app，然后运行。
# 用法：./JjopooPet/run.sh          （debug 构建并运行）
#      ./JjopooPet/run.sh release  （release 构建并运行）

set -e
cd "$(dirname "$0")"

CONFIG="${1:-debug}"
APP_NAME="JjopooPet"
BUILD_DIR=".build/$CONFIG"
APP_BUNDLE="build/$APP_NAME.app"
ASSETS_DIR="../assets"
RES_DIR="Sources/JjopooPet/Resources"

# --- 同步素材 ---
# SPM 要求资源必须在 target 的源码目录里，Bundle.module 才找得到。
# 所以 assets/ 是你维护素材的地方，这里把它同步进去。
# 这样你永远只需要动 assets/，不用管 Sources/ 里的副本。
#
# 素材是 assets/frames/<动作名>/NN.png 的序列帧。SPM 的 .process 会把
# 子目录结构压平，15 个动作各有一个 00.png 会互相覆盖，所以这里
# 主动扁平化成 <动作名>_NN.png，和 Asset.frameURL 的命名对应。
echo "==> 同步 assets/ ..."
mkdir -p "$RES_DIR"
rm -f "$RES_DIR"/*.png 2>/dev/null || true

FRAME_COUNT=0
if [ -d "$ASSETS_DIR/frames" ]; then
  for dir in "$ASSETS_DIR"/frames/*/; do
    [ -d "$dir" ] || continue
    action="$(basename "$dir")"
    for f in "$dir"*.png; do
      [ -f "$f" ] || continue
      cp "$f" "$RES_DIR/${action}_$(basename "$f")"
      FRAME_COUNT=$((FRAME_COUNT + 1))
    done
  done
  echo "    已同步 $FRAME_COUNT 帧，$(ls -d "$ASSETS_DIR"/frames/*/ 2>/dev/null | wc -l | tr -d ' ') 组动作"
else
  echo "    ⚠️  assets/frames/ 不存在"
fi

echo "==> 构建中 ($CONFIG)..."
# 先删掉 SPM 缓存的资源包。增量构建不会清理已删除的素材，
# 不删的话删过的 gif 还会留在 .app 里（表现为「明明删了却还能加载」）。
rm -rf "$BUILD_DIR/${APP_NAME}_${APP_NAME}.bundle"
swift build -c "$CONFIG"

echo "==> 打包 .app ..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# SPM 的资源包放进 Contents/Resources/——Bundle.module 在这里也找得到
# （实测），而且 codesign 对 Resources 只做数据封印，不校验 bundle 格式。
# 放 Contents/MacOS/ 会让 codesign 报「bundle format unrecognized」，
# 整个 app 签不上名。
if [ -d "$BUILD_DIR/${APP_NAME}_${APP_NAME}.bundle" ]; then
  cp -R "$BUILD_DIR/${APP_NAME}_${APP_NAME}.bundle" "$APP_BUNDLE/Contents/Resources/"
fi

cp Info.plist "$APP_BUNDLE/Contents/Info.plist"

# 有 assets/appIcon.png（1024×1024）就转成 .icns 装进包。
# 必须是 .icns 且 Info.plist 声明 CFBundleIconFile，直接扔 png 系统不认。
if [ -f "$ASSETS_DIR/appIcon.png" ]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz "$ASSETS_DIR/appIcon.png" \
      --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null 2>&1
    sips -z $((sz*2)) $((sz*2)) "$ASSETS_DIR/appIcon.png" \
      --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null 2>&1
  done
  iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns" 2>/dev/null \
    && echo "    已生成应用图标"
  rm -rf "$(dirname "$ICONSET")"
fi

# 本地临时签名（资源包在 Resources/ 后才能签成功，别加 --deep）
codesign --force --sign - "$APP_BUNDLE" 2>/dev/null || true

echo "==> 启动 $APP_NAME ..."
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.3
open "$APP_BUNDLE"

echo ""
echo "✅ 已启动。宠物应该出现在屏幕底部中间。"
echo "   退出请运行：pkill -x $APP_NAME"
