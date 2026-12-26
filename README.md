# 双摄拍照（原生 iOS 版）

前后置真同时拍摄，用 Apple 的 `AVCaptureMultiCamSession`（Snapchat 双摄像头同款系统接口）。
网页版做不到这一点（iOS Safari 只许开一个摄像头），原生 App 可以。

功能：前后置同时预览、画中画小窗可拖、点小窗互换大小窗、双摄拍照合成存相册、双摄视频录制（含声音）存相册。界面仿苹果相机简洁版，只留视频/照片。

要求：iPhone XS 或更新（多摄硬件）、iOS 17+。

## 怎么编译（不需要 Mac）

1. 把本目录推到一个 GitHub 仓库（公开仓库的 macOS runner 免费）。
2. GitHub Actions 会自动跑 `.github/workflows/build-ipa.yml`：在 macOS runner 上用 XcodeGen 生成工程、`xcodebuild` 关闭签名编译、打包成未签名 `DualCamera-unsigned.ipa`。
3. 在 Actions 运行页的 Artifacts 里下载 IPA。

也可以在 Actions 页手动点 Run workflow 触发。

## 怎么装到 iPhone（侧载，免费 Apple ID）

未签名 IPA 不能直接装，要用自己的 Apple ID 签名。任选一种工具，都需要一台电脑做首次安装：

- **AltStore / SideStore**：电脑装 AltServer，手机装 AltStore，用免费 Apple ID 签名安装；之后同一 Wi-Fi 下可自动续签（SideStore 可在手机上续签）。
- **Sideloadly**：电脑连接 iPhone，拖入 IPA，填免费 Apple ID 安装。
- **爱思助手**（Windows）：连接 iPhone 后用「IPA 签名」功能签名安装。

限制（免费 Apple ID 签名，不是本项目的问题）：

- 签名 **7 天过期**，过期 App 打不开，要重新签名/续签。
- 免费账号同时最多装 3 个侧载 App。
- 这不是上架 App Store；上架/TestFlight 需要付费开发者账号（99 美元/年）+ 审核。

## 本地开发（有 Mac 时）

```sh
brew install xcodegen
xcodegen generate
open DualCamera.xcodeproj
```

在 Xcode 里选自己的 Team、连真机运行（模拟器没有多摄）。
