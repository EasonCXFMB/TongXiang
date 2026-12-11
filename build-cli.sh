#!/bin/bash
set -e
cd "$(dirname "$0")"
mkdir -p build
COMMON="-fobjc-arc -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=14.2 -I src -framework Foundation -framework CoreAudio -framework CoreFoundation"

vol() { ./build/probe | awk '/\[\*\]/{f=1} f && /VOLUME/{print; exit}' | sed -E 's/.*value=([0-9.]+).*/\1/'; }

echo "=== 输出设备控制能力（声道平衡 / 音量）==="
clang $COMMON cli/probe.m -o build/probe
./build/probe
BEFORE=$(vol)

echo
echo "=== 旁路链路 + 声道矩阵 + 空间布局自检 ==="
clang $COMMON src/AudioEngine.m cli/selftest.m -o build/selftest
./build/selftest
AFTER=$(vol)

echo
echo "=== HomePod 音量还原验证 ==="
echo "自检前=$BEFORE  自检后=$AFTER"
if [ "$BEFORE" = "$AFTER" ]; then echo "[OK] stop 已把系统音量还原"; else echo "[WARN] 音量未完全还原"; fi

echo
echo "=== 崩溃恢复验证（强杀后下次启动自动补还原）==="
clang $COMMON src/AudioEngine.m cli/crashtest.m -o build/crashtest
BASE=$(vol)
./build/crashtest crash
MID=$(vol)
./build/crashtest restore
RESTORED=$(vol)
echo "基准=$BASE  崩溃后=$MID  恢复后=$RESTORED"
if [ "$BASE" = "$RESTORED" ] && [ "$BASE" != "$MID" ]; then
    echo "[OK] 崩溃后成功自动还原 HomePod 音量"
else
    echo "[FAIL] 崩溃恢复未生效"
fi
