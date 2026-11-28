#!/usr/bin/env bash
set -euo pipefail

echo "==> 1. 生成/补齐 iOS 与 Android 原生壳工程..."
flutter create --platforms=ios,android --org com.photoview --project-name photo_view_mobile .

echo "==> 2. 注入 iOS LocalNetwork/Bonjour/Photos 权限与 Android 权限配置..."
python3 scripts/patch_platforms.py

echo "==> 3. 拉取 Flutter 依赖..."
flutter pub get

if [[ "$(uname -s)" == "Darwin" ]] && [[ -f "ios/Podfile" ]]; then
  echo "==> 4. 安装 iOS 原生依赖 (CocoaPods / AMSMB2)..."
  (cd ios && pod install)
fi

echo "==> 完成！接下来可执行："
echo "    - 真机运行 iOS: flutter run -d <你的iPhone设备ID>"
echo "    - 或用 Xcode 打开 ios/Runner.xcworkspace 配置签名并运行"
