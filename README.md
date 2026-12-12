# StableConnect

自己做的 Windows 远程工具。第一个组件是**遥控器**：手机通过 Tailscale 访问电脑上的小网页，一键锁屏、调音量、传剪贴板、看截图。

## 遥控器是怎么工作的

```
iPhone（Safari 网页 / 快捷指令）
   │  http://100.121.210.75:18765      ← 电脑的 Tailscale 地址 + 端口
   │  每个请求都带 X-Token 令牌
   ▼  （Tailscale 加密隧道，外人看不到也连不上）
Windows 电脑：StableConnect.Remote.exe
   │  小型网页服务器（ASP.NET Core），收到请求后调用 Windows 系统接口
   ▼
锁屏 / 睡眠 / 音量键 / 剪贴板 / 截图 / 打开程序
```

为什么安全：

- 程序**只监听 Tailscale 地址和 127.0.0.1**。家里局域网、公网都访问不到。
- 每个 `/api` 请求都要带正确的**令牌**。令牌错误时程序故意晚 1 秒才回复，防止暴力猜测。
- Tailscale 本身对传输做了端到端加密，所以这里用 http 不会被窃听。

## 第一次使用

### 1. 启动程序

在项目根目录运行：

```powershell
dotnet run --project src\StableConnect.Remote
```

窗口会显示手机访问地址，以及配置文件的位置。第一次运行时会自动生成配置文件 `data\config.json`，它放在 exe 旁边，也就是 `src\StableConnect.Remote\bin\Debug\net8.0-windows\data\config.json`。

### 2. 防火墙放行（只需一次，需要管理员权限）

右键开始菜单 →「终端（管理员）」，运行下面这条命令：

```powershell
New-NetFirewallRule -DisplayName "StableConnect 遥控器" -Direction Inbound -Protocol TCP -LocalPort 18765 -RemoteAddress 100.64.0.0/10 -InterfaceAlias Tailscale -Action Allow
```

这条规则只放行**来自 Tailscale 网络、经过 Tailscale 网卡**的连接，范围很小。

如果启动时 Windows 弹出"防火墙已阻止此应用的部分功能"，可以直接点取消，上面这条规则已经够用了。

### 3. 手机上打开

1. 确认 iPhone 的 Tailscale 是连接状态。
2. 用 Safari 打开 `http://100.121.210.75:18765`。
3. 输入令牌。令牌在 `config.json` 的 `Token` 那一行，忽略大小写和横杠，只需要输入一次。
4. 点 Safari 底部的分享按钮 →「添加到主屏幕」，以后就像一个 App 一样打开。

## 功能

| 功能 | 说明 |
|---|---|
| 电脑状态 | CPU、内存、开机时长，每 5 秒刷新一次 |
| 锁屏 / 关显示器 | 立即执行 |
| 睡眠 | 会弹出确认。**睡眠后手机就连不上电脑了**，需要有人在旁边唤醒 |
| 关机 / 取消关机 | 60 秒后关机，在这之前可以取消 |
| 音量 / 播放控制 | 模拟键盘上的多媒体键 |
| 剪贴板 | 手机文字发到电脑；读取电脑剪贴板的文字 |
| 截图 | 截下所有显示器。**电脑锁屏时 Windows 不允许截图** |
| 打开程序 | 只能打开 `config.json` 里 `Apps` 列出的程序 |

### 添加可以打开的程序

编辑 `config.json` 里的 `Apps`，然后重启遥控器：

```json
"Apps": {
  "记事本": "notepad.exe",
  "计算器": "calc.exe",
  "微信": "C:\\Program Files\\Tencent\\WeChat\\WeChat.exe"
}
```

路径里的反斜杠要写成两个 `\\`。

## 用快捷指令调用（比打开网页更快）

所有功能都是普通的 HTTP 接口，iPhone 的「快捷指令」可以直接调用，还可以加到桌面、放进控制中心，或者对 Siri 说"锁电脑"。

### 例子 1：一键锁电脑

1. 打开「快捷指令」→ 右上角 `+` → 添加操作「**获取 URL 内容**」。
2. URL 填 `http://100.121.210.75:18765/api/lock`。
3. 展开「显示更多」：
   - 方法：**POST**
   - 头部：添加一项，键填 `X-Token`，值填你的令牌
4. 把快捷指令命名为「锁电脑」。之后可以对 Siri 说"锁电脑"。

### 例子 2：手机剪贴板发到电脑

1. 操作 1：「**获取剪贴板**」。
2. 操作 2：「**获取 URL 内容**」
   - URL：`http://100.121.210.75:18765/api/clipboard`
   - 方法：**POST**，头部 `X-Token` = 令牌
   - 请求体：**JSON**，添加一个文本字段，键填 `text`，值选择上一步的「剪贴板」

### 例子 3：电脑剪贴板发到手机

1. 「获取 URL 内容」：URL 填 `http://100.121.210.75:18765/api/clipboard`，方法 **GET**，头部 `X-Token` = 令牌。
2. 「**拷贝至剪贴板**」：选择上一步的结果。

## 接口一览

所有接口都需要请求头 `X-Token: 你的令牌`。成功时返回 `{"ok":true,"message":"..."}`，失败时返回 `{"error":"..."}`。

| 方法 | 地址 | 说明 |
|---|---|---|
| GET | `/api/status` | 电脑状态（JSON） |
| POST | `/api/lock` | 锁屏 |
| POST | `/api/monitor-off` | 关闭显示器 |
| POST | `/api/sleep` | 1 秒后睡眠 |
| POST | `/api/shutdown?delay=60` | N 秒后关机（0–3600） |
| POST | `/api/shutdown/cancel` | 取消关机 |
| POST | `/api/key/{up\|down\|mute\|playpause\|next\|prev}?times=5` | 按多媒体键，音量每次 ±2 |
| GET | `/api/clipboard` | 读取电脑剪贴板（纯文本） |
| POST | `/api/clipboard` | 写入电脑剪贴板：JSON `{"text":"..."}` 或纯文本 |
| GET | `/api/screenshot?scale=0.5&quality=70` | 截图（JPEG）。scale 取 0.1–1，quality 取 10–95 |
| GET | `/api/apps` | 可以打开的程序列表 |
| POST | `/api/apps/{名字}` | 打开程序 |

## 实时画面（第一版：只能看）

手机 App 的“实时画面”或网页里的“开始看”：电脑用显卡抓屏（FFmpeg ddagrab）、显卡压缩成 H.264（NVENC），通过 WebRTC 经 Tailscale 直接传到手机，延迟很低。

- 需要 `tools\ffmpeg\ffmpeg.exe`（较新的 FFmpeg，要带 ddagrab 和 h264_nvenc；文件很大，不提交到仓库）。
- 接口：`POST /api/stream/offer?fps=60&mbps=12`，请求体 `{"sdp": "..."}`，返回电脑的 answer；`POST /api/stream/stop` 停止。
- 视频的 UDP 端口只开在 Tailscale 地址上，防火墙规则“StableConnect 实时画面 (UDP)”只允许 100.64.0.0/10。
- 同一时间只能一个人看；手机断开约 15 秒后电脑自动停止抓屏。
- 目前按电脑屏幕原始分辨率传（4K），手机上可以双指放大看细节。以后会加一块和手机尺寸一样的虚拟屏幕，以及触摸操作。
- 开发时可以在电脑上测试手机端代码：`flutter run -d windows -t tool/live_preview.dart --dart-define=TOKEN=...`

## 已知限制

- **必须在你登录 Windows 之后运行**，不能做成系统服务。服务运行在一个看不见的独立会话里，锁屏、剪贴板、截图都会失效。
- **目前需要手动启动**，开机自启还没做。
- 电脑睡眠或关机后，手机无法唤醒它。
- 在 http 网页里，Safari 不允许网页直接写入手机剪贴板。所以"读取电脑剪贴板"后需要长按文字复制；用快捷指令没有这个限制。

## 手机 App（iPhone）

`app/` 是用 Flutter 写的原生 App，功能和网页版一样，连接的是同一个电脑端遥控器。

- **编译**：没有 Mac，所以每次把代码推到 GitHub，GitHub 的苹果电脑会自动编译出安装包（`.github/workflows/ios.yml`）。在仓库的 Actions 页面打开最新一次运行，下载 `StableConnect-ipa`，解压得到 `StableConnect.ipa`。
  更省事：在项目文件夹运行 `powershell -ExecutionPolicy Bypass -File .\tools\ios-build.ps1`，会显示编译进度条，成功后自动把 ipa 下载到 `publish\ios\StableConnect.ipa`（加 `-Start` 是手动开始一次新编译）。
- **安装和续签**：用 AltStore。电脑上运行 AltServer（管理员身份），iPhone 里的 AltStore 安装 ipa。免费 Apple ID 签的 App 7 天过期，手机和电脑在同一个 Wi-Fi 时 AltStore 会在后台自动续签。
  这台电脑自带的 Bonjour（3.0.0.10）一启动就崩溃，AltStore 因此找不到 AltServer。解决办法是 `tools/AltServerLauncher`：它先启动 iTunes 安装包里的新版 Bonjour（`mDNSResponderDLL.dll`），在 127.0.0.1:5354 上把旧版连接转过去，再重启 Apple Mobile Device Service（让它也用上新版 Bonjour，才能在 Wi-Fi 上找到 iPhone），最后启动 AltServer。注意要装苹果官网版 iTunes，商店版 iTunes 会卸掉电脑上的 Apple Mobile Device Support。部署在 `H:\H-Program\AltServer\StableConnect\`，由计划任务“StableConnect AltServer”在登录时以管理员身份运行，日志是旁边的 `launcher.log`。
- **电脑端也能下载安装包**：网页遥控器里有“下载 iPhone 安装包”按钮（接口 `/api/ipa`），把电脑上 `publish\ios\StableConnect.ipa` 发到手机，再到 AltStore 里安装。
- **第一次打开**：填电脑的 Tailscale 地址、端口 18765、令牌（在电脑的 `data\config.json` 里），点“测试连接”再保存。令牌存在 iPhone 钥匙串里。

## 项目结构

```
app/                Flutter 手机 App
  lib/api.dart        调用电脑端接口
  lib/settings.dart   保存连接设置（钥匙串）
  lib/screens/        主界面、设置页、看屏幕
  tool/smoke_test.dart  只读冒烟测试：dart run tool/smoke_test.dart <config.json 路径>
.github/workflows/ios.yml  云端编译 iOS 安装包
src/StableConnect.Remote/
  Program.cs       启动、监听地址、令牌检查、所有接口
  PcActions.cs     具体操作：锁屏、按键、剪贴板、截图、状态（调用 Windows 系统接口）
  AppConfig.cs     读写 data/config.json，生成和校验令牌
  wwwroot/index.html  手机上看到的网页
```
