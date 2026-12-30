# 用 iLoader 在 Windows 上安装 NovaPlayer

当前流程使用 [iLoader 官方项目](https://github.com/nab138/iloader) 通过 USB 给自己的 iPhone 签名安装。iLoader 是第三方应用。[2.4.8 发布说明](https://github.com/nab138/iloader/releases/tag/v2.4.8) 列出了针对 Apple 登录错误 `-20970` 的修复。签名要使用你自己的 Apple 账户，登录过程由本人完成。项目和 GitHub Actions 均无需接收你的凭据。

## 一、首次准备

1. 在 iPhone「设置 → 通用 → 关于本机」确认 iOS 版本至少为 17。准备一根可传数据的 USB 线，双头 USB-C 也可以。
2. Windows 需要 iTunes 提供的设备连接组件。若电脑已能识别手机，可跳过此步。否则从 [Microsoft Store](https://apps.microsoft.com/detail/9pb2mz1zmb1s) 安装 Apple 发布的 iTunes。
3. 如果已安装 iLoader 2.4.8 或更新版本，直接打开。否则从[官方发布页](https://github.com/nab138/iloader/releases)选择 Windows x64 版本，在 64 位 Intel 或 AMD 电脑上运行 `iloader-windows-x64.exe` 安装。下载时核对文件名与官网 SHA-256，勿使用来历不明的修改版。AltServer 无需卸载，也不必同时运行。
4. 准备 `NovaPlayer-unsigned.ipa`。V0.6.0 构建 11 在本机的路径如下。若手头只有 GitHub 下载的 ZIP，参见文末附录。

```text
C:\Users\Es\ios_projects\NovaPlayer\build\iphone\0.6.0-11\NovaPlayer-unsigned.ipa
```

## 二、连接 iPhone 并登录

1. 用数据线连接电脑，保持 iPhone 解锁。如电脑弹窗询问是否允许访问，点「继续」。手机弹出「信任此电脑」时确认是自己的电脑，点「信任」并按提示输入锁屏密码。
2. Windows 开始菜单搜索并打开 `iloader`。在设备栏选择自己的 iPhone。如已显示「当前设备」并且名称正确，可以直接继续。列表为空时按 Ctrl+R 刷新。
3. 在「账户 → Apple ID」点「登录」或「添加账户」。使用 Apple 账户中已验证的邮箱地址及账户密码。建议不勾选「保存凭据」。出现双重认证时，核对登录请求后在 iLoader 弹窗中输入 6 位验证码，点「提交」。不要把密码、验证码或配对文件发给任何人。
4. 确认界面显示已登录的账户和正确的 iPhone。若出现证书、信任或登录错误，先看下方的常见问题。

## 三、导入本地 IPA

1. 在「快捷安装」中点 **导入 IPA（Import IPA）**。无需安装 SideStore 或 LiveContainer，也无需导出配对文件。
2. 在弹出的文件选择窗口底部「文件名」栏中粘贴第一节中的完整路径，点「打开」。请选择 `.ipa` 文件，保留原始压缩结构。
3. 文件选中后 iLoader 会开始「签名并安装应用」。保持网络、数据线连接和手机解锁。若提示已达到证书数量上限，先取消并检查影响，不要直接撤销现有证书。
4. 等待「操作完成」，在手机主屏幕向下滑动，搜索 **NovaPlayer**。第一次打开时如收到授权提示，按第四节处理。

## 四、在手机上完成首次授权

- **提示「未受信任的开发者」**　打开「设置 → 通用 → VPN 与设备管理」，在「开发者 App」下点自己的 Apple 账户，核对后点「信任」并确认。部分系统会要求「允许并重新启动」，请按屏幕提示完成。不要信任陌生企业证书或描述文件。
- **提示需要开发者模式**　打开「设置 → 隐私与安全性 → 开发者模式」，开启开关，选择「重新启动」。重启后解锁，再点「打开」并按提示输入锁屏密码。此模式会放宽部分开发限制，仅在了解风险且需要运行自签名应用时开启。[Apple 开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device/)
- **找不到对应菜单**　先确认安装已成功并尝试打开 NovaPlayer，再回设置搜索「开发者模式」或「设备管理」。如果设备由单位管理且选项受限，请联系管理员。

重新打开 NovaPlayer。看到「打开视频」和「播放测试片」即表示应用已启动。

## 五、用一分钟验收

使用与原版相同的账户和应用标识覆盖安装，无需卸载。V0.6 可以用内置测试片检查新功能，不用另外下载字幕。

1. 在首页选「播放测试片 → MKV」，点字幕气泡 →「试用外挂字幕 → SRT」，等字幕菜单出现 External.srt。
2. 再点字幕气泡 →「搜索台词」，输入「第二段」。点结果，字幕延迟为零时应跳到 00:06 附近。
3. 关闭影片，从「最近播放」重开。确认 External.srt 自动恢复。再选「关闭字幕」并重开，确认字幕仍然关闭。
4. 如果有自己的视频和同名字幕，把它们放进同一文件夹，例如 `电影.mkv` 和 `电影.srt`。在首页点「添加文件夹」，授权后从这个位置打开影片，检查自动匹配。

### 其他功能回归检查

播放内置 MP4，点「… → 投屏」，在系统播放器右下角选择 AirPlay 设备。如果没有电视，可以直接点「返回播放器」检查进度。MKV 请使用控制中心的「屏幕镜像」。

打开首页「播放列表 → 加入两部测试片」，选择顺序连播，再点 Tracks.mkv。点底部书签图标，试试跳到「中段」并添加书签。播放结束后应自动切到 Pattern.mp4。点顶部的锁形图标可防止误碰控件，轻点画面再点「解除锁定」即可恢复。

1. 先调低音量。点「播放测试片 → MKV · 双音轨与中英字幕」。内置样片约 12 秒，结束后可以重播。
2. 点一下画面显示控件。点波形图标，切换 Low 和 High 两条音轨，音高应有明显变化。
3. 点字幕气泡，依次选择中文、英文和关闭。再选「试用外挂字幕 → ASS」，播放到有字幕的位置，画面顶部应出现黄色文字。在字幕气泡菜单选择「字幕同步与样式」可调整出现时间。
4. 要播放自己的影片，回首页点「打开视频 → 浏览」，选择「我的 iPhone」或 iCloud 云盘里已下载的视频。外挂字幕可在字幕菜单里点「加载外挂字幕」，选择 SRT 或 ASS 后点播放继续。更多项目见[真机验收清单](DeviceChecks.md)。

## 六、用 Windows 和 iPhone 测试网络播放

电脑和 iPhone 连接同一可信局域网。此测试不需要 NAS。脚本仅共享内置的两部测试片，局域网内能够连接此端口的设备无需密码即可读取，测试结束后请关闭。

1. 在 Windows PowerShell 运行下面两行，保持窗口打开。只在可信的专用网络中使用。如果系统询问是否向网络开放 Python，请根据网络环境选择，避免在公用网络开放。

```powershell
Set-Location -LiteralPath 'C:\Users\Es\ios_projects\NovaPlayer'
python Scripts/share_samples.py --lan
```

2. 如果检测到多个地址，执行 `ipconfig` 查看连接到手机所在网络的 IPv4 地址，然后把命令中的 `--lan` 换成 `--host 电脑的IPv4地址`。
3. 打开手机 NovaPlayer → 网络播放 → WebDAV，输入窗口中 WebDAV 行的完整地址，点「浏览目录」。在本地网络权限弹窗中允许访问。这个临时服务不做 Bonjour 广播，需手动输入。
4. 选择 Tracks.mkv，确认能播出画面并切换音轨。也可以在「视频地址」里输入窗口中 Video 行的完整地址，测试 MP4 直链和拖动进度。若连接失败，请检查两台设备是否在同一子网，以及路由器是否开启访客隔离。
5. 回电脑窗口按 Ctrl+C 停止测试服务。脚本不会修改系统防火墙或注册后台服务。

## 七、更新与续签

**USB 直装**　免费账户的描述文件通常 7 天后失效。建议第 6 天用同一 Apple 账户重复第二、三节，选择原 IPA 即可重新签名。升级则选新版 IPA，不必先删除旧版。无需每周重新编译。[Apple 免费账户限制](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## 常见问题

| 现象 | 处理 |
| --- | --- |
| iLoader 未找到设备 | 解锁手机、重新插线，在 iTunes 确认能看到设备，再回 iLoader 按 Ctrl+R。首次安装驱动后若 Windows 提示需要重启，保存工作并重启。 |
| 无法导入 IPA | 确认 iLoader 已登录且已选择正确设备。点击「导入 IPA」，只选后缀为 `.ipa` 的文件。 |
| 登录仍提示 `-20970` | 确认当前程序为 iLoader 2.4.8 或更新版本，核对已验证邮箱。暂停重复登录并记录错误码。 |
| 安全证书不受信任、TLS 失败 | 停止输入账户信息。核对系统时间与网络后再试，不要跳过安全验证或安装陌生根证书。 |
| 提示证书数量上限 | 不要直接点「继续」。撤销证书可能使同一证书签过的其他应用无法启动，先确认每张证书的用途。 |
| 提示应用数量达到上限 | 免费账户每台设备最多同时安装 3 个此类应用。先核对已装应用与数据备份，再决定是否释放名额。 |
| 过几天应用无法启动 | 先检查免费签名是否已到期，使用相同账户重新导入 IPA。 |

如需协助，只提供 iOS 版本、出错步骤和错误码。截图请遮住邮箱、设备标识与验证码。

## 附录：从 GitHub 获取新版本

用能访问私有仓库的账户打开 [iOS 工作流](https://github.com/kazeokamali/NovaPlayer/actions/workflows/ios.yml)，选择目标提交对应的成功运行，在 Artifacts 下载 `NovaPlayer-iPhone-unsigned-构建号-尝试次数`。解压外层 ZIP 即可找到 IPA 和校验文件。构建产物保留 14 天，过期后可用 Run workflow 重新运行。下载链接过期与免费签名到期是两件事。

在解压目录中打开 PowerShell，运行下面三行，结果应为 `True`。如不匹配，请重新下载。

```powershell
$actual = (Get-FileHash .\NovaPlayer-unsigned.ipa -Algorithm SHA256).Hash
$expected = (Get-Content .\NovaPlayer-unsigned.ipa.sha256 -Raw).Split(' ')[0]
$actual -eq $expected
```

在项目根目录还可以运行 `python Scripts/verify_ipa.py build/iphone/0.6.0-11/NovaPlayer-unsigned.ipa` 检查未签名包的 iPhoneOS 平台、ARM64 架构、内置资源和 ZIP 完整性。
