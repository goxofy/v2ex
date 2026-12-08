# v2Explore

非官方 V2EX 客户端，支持 **iPhone / iPad（iOS 18+）** 和 **Android 8.0+**。
两端是独立工程，界面和部分功能有差别。

## 能做什么

- 看帖子、回复和图片，浏览节点，搜索社区内容。
- 自定义首页标签，查看关注信息流，收藏帖子和节点。
- 登录后发帖、回帖，自动保存草稿。
- 上传图片到 Imgur，把原图链接插到当前光标位置。
- 查看通知、个人资料，管理官网屏蔽名单。
- 调整主题、字号和阅读样式，保存离线内容。
- 有管理权限的账号可以移动主题，普通账号不会显示入口。

## 怎么用

**只看帖子不用登录。**

- **发帖、回帖、同步关注和收藏**：在设置里选择“在网页中登录”，完成网站验证码和两步验证。成功后会自动返回 App；如果网页已经登录但没有返回，点“重新确认”。Android 的“刷新”只用于重载网页，不等于确认登录。
- **通知等 API 功能**：在设置里填写自己的 V2EX Personal Access Token（PAT）。它和网页登录不是一回事。
- **上传图片**：在“设置 → 图片上传”填写自己的 Imgur **Client ID**，不是 Client Secret。回帖输入栏和新帖“格式”栏都有图片按钮。

图片会传到 Imgur，**发帖之前就可能公开**，不要上传敏感内容。删草稿或取消上传不会删除已经传到图床的图片。

网站验证由 V2EX 决定，App 不绕过验证码或 Cloudflare。系统浏览器里的登录状态不会自动同步到 App。

## 下载 IPA / APK

在本仓库的 Actions 页面选择：

- [Build iOS App](https://github.com/goxofy/v2ex/actions/workflows/ios-build.yml)：生成未签名 IPA。
- [Build Android App](https://github.com/goxofy/v2ex/actions/workflows/android-build.yml)：生成 Release APK。

点 **Run workflow**，选择分支。成功后到运行页面底部的 **Artifacts** 下载，产物保留 7 天。
两个构建互不影响，只能手动启动，不会自动发布 TestFlight 或 GitHub Release。

**安装注意：**

- IPA 需要自己签名后安装，不能直接装到普通 iPhone 上。
- APK 未配置自己的发布密钥时，会用临时 Debug 签名。不同构建之间可能不能覆盖升级，也不能覆盖原作者签名的版本。
- 卸载会丢失本地草稿等数据。要长期使用和升级，请保存自己的签名密钥，不要把密钥提交到仓库。

## 本地构建

### iOS

用支持工程所需 SwiftUI / FoundationModels API 的新版 Xcode，打开 `V2EX.xcodeproj`。
真机运行前，在 **Signing & Capabilities** 里选择自己的 Team。
不要用旧 Xcode 16 构建完整 App，也不需要先运行 XcodeGen。

```sh
xcodebuild -project V2EX.xcodeproj -scheme V2EX \
  -destination 'generic/platform=iOS Simulator' build
```

### Android

用 Android Studio 打开 `android/`，或配置 JDK 21、`JAVA_HOME` 和 `ANDROID_HOME` 后执行：

```sh
./android/gradlew -p android --no-daemon :app:testDebugUnitTest :app:assembleRelease
```

需要 Android SDK `platforms;android-37.0` 和 `build-tools;37.0.0`。
APK 位于 `android/app/build/outputs/apk/release/app-release.apk`。

## 测试

```sh
# macOS：不依赖完整 iOS App 构建的 Swift 回归测试
python3 tests/check-reply-submission.py

# Android 单元测试与检查
./android/gradlew -p android --no-daemon :app:testDebugUnitTest :app:lintDebug
```

网页登录、图片上传等功能的测试与设备验收步骤见 [tests/README.md](tests/README.md)。
自动化测试使用模拟数据，不代表真实账号登录或图床上传已经通过。

## 来源与说明

- iOS 基于 [xinghelee/v2ex](https://github.com/xinghelee/v2ex)。
- Android 基于 [xinghelee/v2ex-android](https://github.com/xinghelee/v2ex-android)，来源版本及许可说明见 [android/UPSTREAM.md](android/UPSTREAM.md)。
- 本仓库不是 V2EX 官方项目，也不是原作者的 TestFlight 发行版。
- 隐私和条款直接放在仓库里，不再部署 GitHub Pages。

[隐私说明](docs/privacy.md) · [使用条款](docs/terms.md)
