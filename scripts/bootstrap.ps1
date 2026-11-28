$ErrorActionPreference = "Stop"

Write-Host "==> 1. 生成/补齐 iOS 与 Android 原生壳工程..." -ForegroundColor Cyan
flutter create --platforms=ios,android --org com.photoview --project-name photo_view_mobile .

Write-Host "==> 2. 注入 iOS 与 Android 局域网及相册权限配置..." -ForegroundColor Cyan
python scripts/patch_platforms.py

Write-Host "==> 3. 拉取 Flutter 依赖..." -ForegroundColor Cyan
flutter pub get

Write-Host "==> 4. 运行静态检查与单元测试..." -ForegroundColor Cyan
flutter analyze
flutter test

Write-Host "`n初始化完成！在 Windows 上可直接调试 Android，或推送至 GitHub 由 Actions 自动构建 iOS .ipa 安装包。" -ForegroundColor Green
