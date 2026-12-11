#!/bin/bash
# 生成可分发的只读压缩 DMG（含 Applications 拖拽入口）
set -euo pipefail
cd "$(dirname "$0")"

APP="TongXiang.app"
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
NAME="TongXiang-${VERSION}"
VOLNAME="同响 ${VERSION}"
STAGE="build/dmg-stage"
RW="build/${NAME}-rw.dmg"
OUTDIR="release"
OUT="${OUTDIR}/${NAME}.dmg"

command -v hdiutil >/dev/null || { echo "缺少 hdiutil"; exit 1; }
[ -d "$APP" ] || { echo "缺少 $APP，请先运行 bash build.sh"; exit 1; }

rm -rf "$STAGE" "$RW" "$OUT"
mkdir -p "$STAGE" "$OUTDIR"

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/安装说明.txt" <<'EOF'
同响 · 安装说明

macOS 14.2+，Apple Silicon / Intel 通用。打开 DMG，把 TongXiang.app 拖进 Applications 即可，无需安装器。

未做 Apple 开发者签名与公证，首次打开若提示「无法验证开发者」：右键 app →「打开」→ 再点「打开」，或在终端执行 xattr -cr /Applications/TongXiang.app。

使用：在「系统设置 → 声音」把输出选为 HomePod → 点菜单栏喇叭图标 →「刷新」→「启用本机扬声器同步输出」，首次请在系统弹窗中允许「系统音频录制」。本机先响就拖「同步校准」滑块（通常 1500–2500 ms）。

本软件不访问麦克风、不录音、不写文件、不联网；音频只在内存实时转发，用于把同一路声音补送到 MacBook 扬声器。完整说明见仓库 README。
EOF
find "$STAGE" -name '.DS_Store' -delete

echo "=== 创建可写镜像 ==="
hdiutil detach "/Volumes/$VOLNAME" -force >/dev/null 2>&1 || true
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -ov -format UDRW "$RW" >/dev/null
hdiutil attach -readwrite -noverify -noautoopen "$RW" >/dev/null
sleep 1

# 设置简洁的 Finder 图标视图；若系统不允许自动化控制 Finder，则跳过（不影响 DMG 可用性）
cat > build/dmg-layout.applescript <<EOF
tell application "Finder"
    tell disk "$VOLNAME"
        open
        delay 0.5
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 760, 460}
        set opts to icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 88
        set background color of opts to {65535, 65535, 65535}
        try
            set position of item "TongXiang.app" of container window to {150, 150}
        on error
            try
                set position of item "TongXiang" of container window to {150, 150}
            end try
        end try
        try
            set position of item "Applications" of container window to {410, 150}
        end try
        try
            set position of item "安装说明.txt" of container window to {280, 300}
        end try
        close
    end tell
end tell
EOF
echo "=== 设置 DMG 视图布局 ==="
perl -e 'alarm 25; exec @ARGV' osascript build/dmg-layout.applescript >/dev/null 2>&1 \
  && echo "布局已应用" || echo "（系统未允许 Finder 自动化，跳过布局，DMG 功能不受影响）"

hdiutil detach "/Volumes/$VOLNAME" -force >/dev/null

echo "=== 转换为只读压缩镜像 ==="
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
rm -f "$RW" build/dmg-layout.applescript
rm -rf "$STAGE"

echo "=== 校验镜像 ==="
hdiutil verify "$OUT"
echo "完成: $(pwd)/$OUT  ($(du -h "$OUT" | awk '{print $1}'))"
