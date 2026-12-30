# 在 Windows 和 iPhone 上试用 NovaPlayer

需要 iOS 17 或更新版本。构建服务不接触 Apple 账户、证书或密码。未签名 IPA 不能直接点开安装，也不能直接提交 TestFlight。

## 下载并验证

1. 用有权访问私有仓库的 GitHub 账户打开 [iOS 工作流](https://github.com/kazeokamali/NovaPlayer/actions/workflows/ios.yml)，选择目标提交对应的成功构建。每次推送到 main 都会先运行模拟器测试，再生成 Release 真机包。也可选择 Run workflow 手动触发。
2. 在页面下方 Artifacts 下载 `NovaPlayer-iPhone-unsigned-构建号-尝试次数`，只解压外层 ZIP。构建产物默认保留 14 天。链接过期后可以重新运行工作流。
3. 在解压目录打开 PowerShell，运行以下命令。结果应为 `True`。不匹配时请停止安装并重新下载。

```powershell
$actual = (Get-FileHash .\NovaPlayer-unsigned.ipa -Algorithm SHA256).Hash
$expected = (Get-Content .\NovaPlayer-unsigned.ipa.sha256 -Raw).Split(' ')[0]
$actual -eq $expected
```

如果本地有项目源码和 Python 3.9 或更新版本，还可以在项目根目录运行 `python Scripts/verify_ipa.py <IPA路径>`，检查目标平台、架构、资源和 ZIP 完整性。该脚本用于检查签名前的构建。

## 通过 AltStore Classic 本地签名

AltStore Classic 是第三方工具。仅从[官方 Windows 安装教程](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)获取安装文件，先了解账户认证和开发者模式的要求，再决定是否使用。

1. 按教程在 Windows 上准备 Apple 组件与 AltServer，使用 USB 数据线连接并信任自己的电脑。通过 AltServer 将 AltStore Classic 安装到 iPhone，按教程在手机上完成开发者信任和开发者模式设置。
2. 将 `NovaPlayer-unsigned.ipa` 通过自己的 iCloud 云盘或其他私有文件传输方式保存到 iPhone 的“文件”。保持 AltServer 运行，电脑与手机连接同一局域网或使用 USB。
3. 进入 AltStore Classic 的 My Apps，点“+”选择 IPA。由你本人在本地完成 Apple 账户认证。不要把密码、验证码或私钥写进仓库、工作流或聊天。
4. 打开 NovaPlayer，先调低音量，点“播放测试片”→“MKV”。用波形按钮测试高低音切换，用字幕按钮测试中英文和外挂字幕。再按[真机验收清单](DeviceChecks.md)测试自己的视频。
5. 免费签名通常 7 天到期。让手机能连接 AltServer，在到期前通过 [My Apps → Refresh All](https://faq.altstore.io/altstore-classic/your-altstore) 续签。更新版本时重新下载并导入新的 IPA。

## 构建说明

本项目用标准的 `Payload/NovaPlayer.app` 目录生成未签名 IPA。模拟器与真机编译在同一台 macOS 运行器上依次执行，共用一次依赖安装。真机包只含 arm64 架构，使用 GitHub 运行编号作为构建号。若云端打包失败，检查工作流中第一处失败的步骤，避免误用其他提交的旧包。
