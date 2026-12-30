# 用 Windows 把 NovaPlayer 安装到自己的 iPhone

第一次试播建议用 USB 直装。电脑运行 AltServer，手机直接安装 NovaPlayer，无需先装手机端 AltStore，也无需把 IPA 传到手机。免费签名通常 7 天有效。若希望在手机上续签，可改用文末的 AltStore Classic 方案。

## 一、准备电脑和手机

1. **iPhone** 打开「设置 → 通用 → 关于本机」，确认 iOS 版本至少为 17。准备能传输数据的 USB 线，以及可以接收双重认证验证码的 Apple 账户。
2. **Windows** 打开 [Microsoft Store 的 iTunes 页面](https://apps.microsoft.com/detail/9pb2mz1zmb1s)，点「获取」或「安装」。也可以直接打开 Microsoft Store，搜索 iTunes，核对发布者为 Apple Inc.。安装后打开 iTunes，在「账户 → 登录」完成登录。
3. 到 [AltStore 官方 Windows 安装页](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)，点击 **AltServer for Windows** 下载。当前 Windows 指南使用商店版 iTunes，无需另外安装 iCloud。
4. 打开「下载」，右键 `AltInstaller.zip` →「全部解压」→「提取」。打开解压后的文件夹，运行 `Setup.exe`，按照向导安装。
5. 在开始菜单搜索 `AltServer`，右键选择「以管理员身份运行」。AltServer 通常没有主窗口。看右下角时钟旁的 **∧**，鼠标悬停在菱形图标上，应显示 **AltServer**。如需联网发现设备，仅在自己信任的专用网络上允许访问。

## 二、确认 iTunes 识别手机

1. 解锁 iPhone，用数据线连接自己的电脑。若 iTunes 询问是否允许访问，点击「继续」。手机弹出「要信任此电脑吗？」时点「信任」，按提示输入手机锁屏密码。
2. 在 iTunes 窗口左上方找小手机图标，点击后应看到自己的设备名称、容量和系统版本。**看不到手机时先排查连接，不要继续签名。**
3. 首次直装全程保持 USB 连接。以后如需通过 Wi-Fi 连接，在 iTunes 点手机图标 →「摘要」→「选项」→ 勾选「通过 Wi-Fi 与此 iPhone 同步」→「应用」。详细位置见 [Apple 中文说明](https://support.apple.com/zh-cn/108347)。安装应用无需同步音乐、照片或影片。如果提示要「抹掉并同步」，请取消。

## 三、在电脑上选 IPA 并签名

1. 确认 iPhone 保持解锁、电脑和手机都能联网。展开 Windows 任务栏右下角的 **∧**。
2. **先按住键盘 Shift 键，再点击 AltServer 菱形图标**。等菜单展开再松开 Shift。若普通点击无反应，可按住 Shift 右键点击。选 **Sideload .ipa… → 你的 iPhone 名称**。直接点击通常显示的是 Install AltStore。参见 [AltServer 官方说明中的 Direct .ipa Sideloading](https://faq.altstore.io/release-notes/altserver)。
3. 在文件选择窗口底部的「文件名」框粘贴 IPA 的完整路径，再点「打开」。本机首次构建的文件位置如下。

```text
C:\Users\Es\ios_projects\NovaPlayer\build\iphone\NovaPlayer-unsigned.ipa
```

4. 只选扩展名为 `.ipa` 的文件。不要打开 `artifact.zip` 或 `.sha256`，不要解压 IPA。
5. AltServer 是第三方签名工具。确认使用的是从官方网站获取的程序，再在其本机弹窗中输入自己的 Apple 账户和密码。如出现双重认证，核对登录请求后按提示输入验证码。不要把凭据发给他人或写进项目。若提示撤销现有开发证书，先取消并确认是否会影响其他已安装的开发应用。
6. 等待电脑提示安装成功。回到 iPhone 主屏幕向下滑，搜索 **NovaPlayer**。若图标已出现但点不开，继续下一节。

## 四、在手机上完成首次授权

- **提示「未受信任的开发者」**　打开「设置 → 通用 → VPN 与设备管理」，在「开发者 App」下点自己的 Apple 账户，核对后点「信任」并确认。部分系统会要求「允许并重新启动」，请按屏幕提示完成。不要信任陌生企业证书或描述文件。
- **提示需要开发者模式**　打开「设置 → 隐私与安全性 → 开发者模式」，开启开关，选择「重新启动」。重启后解锁，再点「打开」并按提示输入锁屏密码。此模式会放宽部分开发限制，仅在了解风险且需要运行自签名应用时开启。[Apple 开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device/)
- **找不到对应菜单**　先确认安装已成功并尝试打开 NovaPlayer，再回设置搜索「开发者模式」或「设备管理」。如果设备由单位管理且选项受限，请联系管理员。

重新打开 NovaPlayer。看到「打开视频」和「播放测试片」即表示应用已启动。

## 五、用一分钟验收

1. 先调低音量。点「播放测试片 → MKV · 双音轨与中英字幕」。内置样片约 12 秒，结束后可以重播。
2. 点一下画面显示控件。点波形图标，切换 Low 和 High 两条音轨，音高应有明显变化。
3. 点字幕气泡，依次选择中文、英文和关闭。再选「试用外挂字幕 → ASS」，播放到有字幕的位置，画面顶部应出现黄色文字。点计时器可调整字幕出现时间。
4. 要播放自己的影片，回首页点「打开视频 → 浏览」，选择「我的 iPhone」或 iCloud 云盘里已下载的视频。外挂字幕可在字幕菜单里点「加载外挂字幕」，选择 SRT 或 ASS 后点播放继续。更多项目见[真机验收清单](DeviceChecks.md)。

## 六、更新与续签

**USB 直装**　免费账户的描述文件通常 7 天后失效。建议第 6 天用同一 Apple 账户重复第二、三节，选择原 IPA 即可重新签名。升级则选新版 IPA，不必先删除旧版。无需每周重新编译。[Apple 免费账户限制](https://developer.apple.com/help/account/basics/about-your-developer-account/)

**可选的 AltStore Classic 方式**　希望在手机上管理续签时再选这条路线。普通点击电脑端 AltServer 图标 → Install AltStore → 设备名称，完成认证及第四节授权。把 IPA 通过自己的 iCloud 云盘等私有渠道存入 iPhone「文件」。打开 AltStore Classic → My Apps → 左上角「+」→ 选择 IPA。以后保持 AltServer 运行，通过 USB 或同一局域网连接，在到期前点 [Refresh All](https://faq.altstore.io/altstore-classic/your-altstore)。电脑直装的应用不会自动由手机端管理。

## 常见问题

| 现象 | 处理 |
| --- | --- |
| 右下角没有菱形图标 | 在开始菜单重新启动 AltServer，查看时钟旁的隐藏图标。 |
| iPhone 只充电，iTunes 看不到 | 解锁手机，换一根支持数据传输的线，直接连接电脑 USB 口，重新确认信任提示。 |
| 菜单里只有 Install AltStore | 先关菜单，按住 Shift 后再点图标。确认使用最新版 Windows AltServer。 |
| AltServer 没列出 iPhone | 保持 iTunes 能识别手机，拔插后重新启动 AltServer，优先使用 USB。 |
| 提示应用数量达到上限 | 免费账户每台设备最多同时安装 3 个此类应用。先核对已装应用与数据备份，再决定是否释放名额。 |
| 签名认证失败或反复要求验证码 | 先确认 iTunes 能用该账户登录，检查 AltServer 更新，记录错误码。不要反复提交验证码。 |
| 几天后提示应用不可用 | 先确认免费签名是否到期，按原安装方式续签。 |

仍有问题时，请记录 iOS 版本、卡在哪一步、报错原文或错误码。发截图前遮住邮箱、设备序列号和验证码。

## 附录：从 GitHub 获取新版本

用能访问私有仓库的账户打开 [iOS 工作流](https://github.com/kazeokamali/NovaPlayer/actions/workflows/ios.yml)，选择目标提交对应的成功运行，在 Artifacts 下载 `NovaPlayer-iPhone-unsigned-构建号-尝试次数`。解压外层 ZIP 即可找到 IPA 和校验文件。构建产物保留 14 天，过期后可用 Run workflow 重新运行。下载链接过期与免费签名到期是两件事。

在解压目录中打开 PowerShell，运行下面三行，结果应为 `True`。如不匹配，请重新下载。

```powershell
$actual = (Get-FileHash .\NovaPlayer-unsigned.ipa -Algorithm SHA256).Hash
$expected = (Get-Content .\NovaPlayer-unsigned.ipa.sha256 -Raw).Split(' ')[0]
$actual -eq $expected
```

在项目根目录还可以运行 `python Scripts/verify_ipa.py build/iphone/NovaPlayer-unsigned.ipa` 检查未签名包的 iPhoneOS 平台、ARM64 架构、内置资源和 ZIP 完整性。
