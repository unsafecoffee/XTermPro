#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
echo "正在构建 XTerm Pro（Apple Silicon 和 Intel）"
Scripts/package
echo "已验证应用签名和两种架构"
echo "应用位于 $PWD/dist/XTerm Pro.app"
echo "压缩包位于 $PWD/dist/XTerm-Pro-universal.zip"
