#!/bin/bash
set -e
cd "$(dirname "$0")"

APP="TongXiang.app"
mkdir -p "$APP/Contents/MacOS"
cp resources/Info.plist "$APP/Contents/Info.plist"

# 分发版同时支持 Apple Silicon 与 Intel Mac
clang -fobjc-arc -O2 -Wall -Wextra -Wno-unused-parameter \
  -mmacosx-version-min=14.2 \
  -arch arm64 -arch x86_64 \
  -I src \
  -framework Cocoa -framework CoreAudio -framework CoreFoundation \
  src/AudioEngine.m src/AppDelegate.m src/main.m \
  -o "$APP/Contents/MacOS/TongXiang"

# 固定签名标识，避免重新构建后系统音频录制授权反复失效
codesign --force --sign - --identifier com.tongxiang.dualcast "$APP" >/dev/null 2>&1 || true
echo "构建完成: $(pwd)/$APP"
