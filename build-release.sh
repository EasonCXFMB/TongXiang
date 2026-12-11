#!/bin/bash
# 组装 GitHub Release 上传文件：DMG + 源码 zip + 校验和
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(plutil -extract CFBundleShortVersionString raw TongXiang.app/Contents/Info.plist)
NAME="TongXiang-${VERSION}"
OUTDIR="release"
STAGE="build/src-stage/${NAME}"

echo "=== 1/4 构建 DMG ==="
bash build-dmg.sh

echo "=== 2/4 打包源码 ==="
rm -rf build/src-stage
mkdir -p "$STAGE"
cp -R src cli resources "$STAGE/"
cp build.sh build-cli.sh build-dmg.sh build-release.sh README.md .gitignore "$STAGE/"
[ -f TECHNICAL.md ] && cp TECHNICAL.md "$STAGE/"
find "$STAGE" -name '.DS_Store' -delete
(cd build/src-stage && zip -r -q -X "../../$OUTDIR/${NAME}-source.zip" "$NAME")
rm -rf build/src-stage

echo "=== 3/4 生成 SHA256 校验和 ==="
(cd "$OUTDIR" && shasum -a 256 "${NAME}.dmg" "${NAME}-source.zip" > SHA256SUMS.txt)

echo "=== 4/4 校验 ==="
(cd "$OUTDIR" && shasum -a 256 -c SHA256SUMS.txt)

echo
echo "=== release/ 文件清单 ==="
ls -lh "$OUTDIR"
echo
echo "GitHub Release 附件: ${NAME}.dmg / ${NAME}-source.zip / SHA256SUMS.txt"
echo "仓库根目录文件:     README.md / TECHNICAL.md(如有) / .gitignore"
echo "Release 说明框:      RELEASE_NOTES.md（直接粘贴）"
