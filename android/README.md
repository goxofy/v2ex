# V2EX for Android

非官方 V2EX 客户端，支持 Android 8.0+。用 Kotlin 和 Jetpack Compose 编写。
当前功能、登录方式、图片上传和下载说明见[根 README](../README.md)。

## 构建

配置 JDK 21、`JAVA_HOME` 和 `ANDROID_HOME`，安装 Android SDK `platforms;android-37.0`、`build-tools;37.0.0`，在本目录执行：

```sh
./gradlew --no-daemon :app:testDebugUnitTest :app:assembleRelease :app:lintRelease
```

APK：`app/build/outputs/apk/release/app-release.apk`。
也可以在本仓库 Actions 中手动运行 **Build Android App**，从 Artifacts 下载。
未配置发布密钥时使用 Debug 签名，不保证不同构建能够覆盖升级；请保存自己的签名密钥。

## 使用提醒

- 浏览公开内容不用登录；发帖、回复、同步收藏等需要内嵌网页登录。
- 网页已经登录却没有返回时，点标题栏下方的“重新确认”，保留当前会话并检查设置页。“刷新”只重载网页，可能重新打开登录页，不要用它代替确认。验证码、两步验证和 Cloudflare 仍由网站处理，App 不绕过。
- 通知列表等 API 功能还需要同一账号的 PAT。
- Imgur 上传需要自己的 Client ID；图片可能在发帖前公开，取消或删草稿不会删除远端图片。
- 定时通知受 Android 后台限制，不是实时推送。崩溃日志只保存在本机，不自动上传。
- 测试和设备验收步骤见 [tests/README.md](../tests/README.md)。

## 来源

基于 [xinghelee/v2ex-android](https://github.com/xinghelee/v2ex-android)，导入版本与许可说明见 [UPSTREAM.md](UPSTREAM.md)。
本仓构建不等于上游 Releases，签名也可能不同。

[隐私说明](../docs/privacy.md) · [使用条款](../docs/terms.md)
