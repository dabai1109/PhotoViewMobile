# 光匣 (PhotoViewMobile)

面向 iOS（兼顾 Android 跨平台扩展）的轻量级局域网照片查看器。无需在 Windows 电脑安装任何第三方服务端，通过原生 **SMB2/3** 协议直连 Windows 共享文件夹，采用 **EXIF 头部切片极速加载引擎** 与 **系统相册零重编码无损原片写入**，让浏览数千张局域网照片宛如本地相册般丝滑。

---

## 核心特性

1. **零部署直连 Windows 共享文件夹（SMB2/3）**
   - iOS 原生桥接 [`AMSMB2`](https://github.com/amosavian/AMSMB2)（基于 `libsmb2`，同时支持 Swift Package Manager 与 CocoaPods），Android 端桥接 `smbj 0.15.0`。
   - **双引擎局域网主机发现**：Bonjour (`_smb._tcp`) + 同网段 Wi-Fi 445 端口并发探测（精准捕获默认不广播 mDNS 的 Windows 10/11 电脑）。
   - 支持多 Windows 共享源收藏、访客登录、账户登录，**密码独立加密存于 iOS Keychain / Android Keystore**，绝不落盘明文。

2. **EXIF 头部切片 + 三级缓存极速加载引擎**
   - **Range Read 头部切片**：针对 JPG / HEIC 等照片，原生层优先仅读取文件前 **128KB** 提取内嵌 EXIF 缩略图，避免下载整张 10~20MB 原图，网络流量节省 **95%+**；无内嵌缩略图时自动在原生侧通过 Apple `ImageIO` 硬解降采样后回传，杜绝内存飙升。
   - **三级缓存与并发调度**：L1 内存 LRU（首帧同步零闪烁） + L2 磁盘 SHA-256 指纹持久化（Windows 原文件修改自动失效） + 可取消的离屏排队并发池（快速滚动时立撤滑出屏幕的请求）。
   - **大图前后原片预加载**：打开大图瞬间先展示内存缩略图，后台自动预取当前与前后各 2 张原片至临时盘缓存，左右翻页秒开。

3. **单张 / 批量无损保存原片到系统相册**
   - iOS 直接调用 `PHPhotoLibrary` (`PHAssetCreationRequest.addResource(with: .photo, fileURL: ...)`) 将流式下载的原始字节流导入相册，**100% 零重编码，完整保留原格式（HEIC/JPG/PNG/WebP/GIF）、EXIF 拍摄参数、拍摄日期与 GPS**。
   - 若原片已在查看大图时预加载完成，点击「保存原片」可实现 **0 秒直存**；批量多选支持实时进度条与随时取消。

4. **摄影师级暗房质感 UI 与 EXIF 详情**
   - 默认徕卡暗房深黑 + 暖琥珀铜金视觉风格（支持切换相纸浅色与跟随系统），沉浸式大图支持双指缩放、双击定点放大、下拉渐隐关闭、上滑直看 EXIF 四格等宽数字参数面板（光圈 / 快门 / ISO / 焦距 / 相机与镜头型号）。
   - 内置 **暗房演示图库（Demo Mode）**，无需连接局域网即可直接试看全部功能。

---

## 目录结构

```text
PhotoViewMobile/
├── lib/
│   ├── main.dart / app.dart                # 应用入口与双主题配置
│   ├── core/                               # 暗房色板、毛玻璃、非阻塞 Toast、格式工具与 DI
│   ├── data/
│   │   ├── models/                         # SmbSource / SmbEntry / PhotoExif / DiscoveredHost
│   │   ├── cache/photo_cache_manager.dart  # L1/L2 缓存、原片预加载、并发调度与流量统计
│   │   └── repositories/                   # 原生 SMB 仓储、Keychain 凭据中心与离线演示仓储
│   └── features/
│       ├── sources/                        # 局域网雷达发现 + 多共享源管理 + 共享列表选择
│       ├── gallery/                        # 极速网格画廊 + 面包屑导航 + 排序筛选 + 批量存原片
│       ├── viewer/                         # 沉浸式大图查看器 + 两阶段缩放 + EXIF 详情面板
│       └── settings/                       # 缓存统计清理 + 引擎并发调优 + Windows 共享速查
├── packages/smb_native_bridge/             # 本地原生 SMB2/3 插件
│   ├── ios/smb_native_bridge/              # SwiftPM (Package.swift) + Podspec + 6 个 Swift 模块
│   └── android/                            # Gradle (smbj 0.15.0) + 6 个 Kotlin 模块
├── scripts/
│   ├── bootstrap.sh / bootstrap.ps1        # 一键补齐 Flutter 平台壳工程并注入原生权限
│   └── patch_platforms.py                  # 自动写入 iOS LocalNetwork/Bonjour/Photos 权限
├── .github/workflows/build.yml             # 云端自动构建无签名 iOS .ipa 与 Android .apk
└── test/                                   # 单元测试与 Widget 烟雾测试
```

---

## 快速构建与安装到 iPhone

> 本项目将原生 SMB2 能力封装为标准本地插件 `packages/smb_native_bridge`，避免在 Windows 下手写损坏的 `project.pbxproj`。只需执行一次引导脚本，或直接推送至 GitHub 触发云端构建即可。

### 方式 A：在 macOS 上用 Xcode 真机编译安装（推荐）

```bash
# 1. 确保已安装 Flutter (3.27+) 与 Xcode
./scripts/bootstrap.sh

# 2. 用 Xcode 打开 ios/Runner.xcworkspace，选择你的 Apple ID 签名后点击 Run
# 或直接命令行运行至已连接的 iPhone：
flutter run -d <你的iPhone设备ID>
```

### 方式 B：纯 Windows 环境通过 GitHub Actions 云打包 `.ipa`（无 Mac 也能装！）

1. 将本仓库推送到你的 GitHub 仓库（公开或私有均可）。
2. 在仓库的 **Actions** 页面运行 **Build & Verify PhotoViewMobile** 工作流。
3. 构建完成后下载 Artifact 中的 `PhotoViewMobile-unsigned.ipa`。
4. 使用 **AltStore / SideStore / Sideloadly / TrollStore** 安装到 iPhone 即可使用。

### 方式 C：Windows 上调试 Android 或运行测试

```powershell
# 确保已安装 Flutter SDK
.\scripts\bootstrap.ps1
flutter run
```

---

## Windows 10/11 共享文件夹配置要点

1. 右键要浏览的照片文件夹 → **属性** → **共享** → **高级共享** → 勾选 **共享此文件夹**，记下共享名（例如 `Photos`）。
2. 打开 Windows **设置 → 网络和 Internet → WLAN**，将当前 Wi-Fi 网络配置文件设为 **专用网络**（放行局域网 SMB 445 端口）。
3. 在 App 中输入 Windows 电脑 IP（或点击局域网自动发现的设备），填写你的 Windows 用户名与密码（若登录的是 Microsoft 账号，请填写完整邮箱和账号密码，**不要填 4 位 PIN 码**）。
