# NovaPlayer

面向 iPhone 和 iPad 的本地视频播放器，最低支持 iOS 17。V0.1 用于验证多格式播放、音轨与字幕切换，界面使用 SwiftUI，播放内核为 MobileVLCKit 3.7.5。

## 在 Windows 上通过 iLoader 安装到 iPhone

打开 [iOS 构建记录](https://github.com/kazeokamali/NovaPlayer/actions/workflows/ios.yml)，选择成功的构建，在 Artifacts 下载 `NovaPlayer-iPhone-unsigned-…`。解开外层 ZIP 后保留完整的 `.ipa` 文件。它是未签名的 iPhone 真机版本，需先用自己的 Apple 账户在本地签名才能安装。详见 [Windows 安装指南](Docs/WindowsInstall.md)。

## 在 Mac 上运行

需要 Xcode 16 或更新版本、一个可用的 iOS 模拟器和 CocoaPods。

```sh
git clone git@github.com:kazeokamali/NovaPlayer.git
cd NovaPlayer
pod install
open NovaPlayer.xcworkspace
```

选择 NovaPlayer 方案和 iPhone 或 iPad 模拟器，按 ⌘R。使用真机时，在 Signing & Capabilities 中选择个人或开发团队，必要时修改 Bundle Identifier。不要提交签名文件。首次安装依赖需要网络。

## 试播

1. 在首页选择「播放测试片」→「MKV」。12 秒测试片带有两条不同音高的音轨和中英内嵌字幕。测试时先调低音量。
2. 点波形图标切换音轨，点字幕气泡切换语言或关闭字幕。点计时器以 0.1 秒为单位调节字幕，正值延后，负值提前。
3. 点画面隐藏或显示控件。进度条、前后十秒以及播放结束后的重播均可直接操作。
4. 播放测试片时，从字幕菜单选择「试用外挂字幕」，直接试用 [SRT](Samples/External.srt) 和 [ASS](Samples/External.ass)。SRT 为中文两段，ASS 为画面顶部的黄色英文。
5. 点击「打开视频」在“文件”中选择本地 MP4、MKV 等文件。点击「加载外挂字幕」会暂停播放，选好文件后点播放继续。
6. 只读取用户选择的文件，关闭或换片后释放访问权限。建议先将云端文件下载到设备。视频和字幕均无需上传服务器。

## 测试与边界

```sh
pod install
bash Scripts/test.sh
bash Scripts/package-ios.sh
```

测试会选择本机可用的 iPhone 模拟器，覆盖文件类型过滤、轨道 ID、时间换算，以及使用实际内核打开测试片、切换音轨与内嵌字幕、调节延迟和挂载外挂字幕。每次推送到 main 后 [GitHub Actions](https://github.com/kazeokamali/NovaPlayer/actions) 在 macOS 上运行同一脚本。

[测试素材生成脚本](Scripts/make_samples.py) 仅在重新生成样片时需要 Python 3 和带 libx264 的 FFmpeg。样片使用合成色条与单频信号，不含第三方影片。

V0.1 暂不保存历史或文件夹授权，不提供后台播放、画中画和网络媒体库。容器可打开不代表所有编码都能解码。模拟器不能判定真机硬件解码、HDR、发热或功耗，详见[真机验收清单](Docs/DeviceChecks.md)。

## 源码与依赖

- `NovaPlayer/Playback/PlaybackEngine.swift` 定义播放接口和轨道数据，`VLCEngine.swift` 对接内核。
- `PlayerModel.swift` 管理文件访问和播放会话，`PlayerView.swift` 提供 SwiftUI 界面。
- [MobileVLCKit 3.7.5](https://github.com/videolan/vlckit/tree/3.7.5) 通过 CocoaPods 引入。仓库内不包含第三方二进制库。对外分发前需核对实际依赖、LGPL 许可声明和对应源码及重新链接要求。
