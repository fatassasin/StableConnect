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

### 1. 安装并启动

在项目根目录运行（第一次要几分钟，主要是打包界面编辑器）：

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\install-remote.ps1
```

它会把遥控器装到 `publish\remote`、界面编辑器装到 `publish\editor`，设成**开机自动启动**，然后在后台启动。以后改了代码，再运行一次就是更新（加 `-NoEditor` 只更新遥控器，快很多）。

遥控器**没有窗口**，只在任务栏右下角有一个图标（可能藏在 `^` 里面）。左键点一下 = 打开界面编辑器（直接进"编辑主页"）；右键图标：

| 菜单 | 作用 |
|---|---|
| 第二行 | 手机访问地址，或者"正在等待 Tailscale"之类的状态 |
| 打开界面编辑器（左键点图标也行） | 打开电脑上的手机模拟器（见下面"编辑主页"） |
| 查看运行记录 | 谁在什么时候做了什么、出错原因。也存在 `data\logs` 里，保留 14 天 |
| 打开配置文件夹 | `config.json`（令牌、程序列表）、`layout.json`（主页布局）所在的文件夹 |
| 开机自动启动 | 打勾 = 登录 Windows 后自动运行。写在"当前用户"的启动项里，任务管理器的"启动应用"页也能关 |
| 退出遥控器 | 先停掉看屏幕、把分辨率和显示器改回原样，再退出 |

- 第一次运行时会生成配置文件 `publish\remote\data\config.json`。如果以前用过开发版，安装脚本会把开发版的配置搬过来，令牌不变。
- 同一时间只能运行一个遥控器；再打开一次只会弹出运行记录窗口。
- 命令行里可以 `StableConnect.Remote.exe --quit` 让它正常退出（安装脚本就是这样换新版本的）。
- 开发时也可以直接 `dotnet run --project src\StableConnect.Remote`（要先退出安装版，端口只有一个）。

### 2. 防火墙放行（只需一次，需要管理员权限）

右键开始菜单 →「终端（管理员）」，运行下面这条命令：

```powershell
New-NetFirewallRule -DisplayName "StableConnect 遥控器" -Direction Inbound -Protocol TCP -LocalPort 18765 -RemoteAddress 100.64.0.0/10 -InterfaceAlias Tailscale -Action Allow
```

这条规则只放行**来自 Tailscale 网络、经过 Tailscale 网卡**的连接，范围很小。

实时画面的视频走 UDP，还需要放行安装版的程序（同样只允许 Tailscale 网络）：

```powershell
New-NetFirewallRule -DisplayName "StableConnect 实时画面 (UDP，安装版)" -Direction Inbound -Protocol UDP -RemoteAddress 100.64.0.0/10 -Program "S:\S-Program\文档\_Code\Claude_code\StableConnect\publish\remote\StableConnect.Remote.exe" -Action Allow
```

如果启动时 Windows 弹出"防火墙已阻止此应用的部分功能"，可以直接点取消，上面这条规则已经够用了。

### 3. 手机上打开

1. 确认 iPhone 的 Tailscale 是连接状态。
2. 用 Safari 打开 `http://100.121.210.75:18765`。
3. 输入令牌。令牌在 `config.json` 的 `Token` 那一行，忽略大小写和横杠，只需要输入一次。
4. 点 Safari 底部的分享按钮 →「添加到主屏幕」，以后就像一个 App 一样打开。

## 功能

| 功能 | 说明 |
|---|---|
| 实时画面 | 主页最上面的大卡片（原来的 CPU / 内存卡片换成了它），显示电脑连没连上，点一下进实时画面 |
| 锁屏 / 关显示器 | 立即执行 |
| 睡眠 | 会弹出确认。**睡眠后手机就连不上电脑了**，需要有人在旁边唤醒 |
| 关机 / 取消关机 | 60 秒后关机，在这之前可以取消 |
| 音量 / 播放控制 | 模拟键盘上的多媒体键 |
| 剪贴板 | 手机文字发到电脑；读取电脑剪贴板的文字 |
| 截图 | 截下所有显示器。**电脑锁屏时 Windows 不允许截图** |
| 打开程序 | 只能打开 `config.json` 里 `Apps` 列出的程序 |
| 照片传到电脑 | 从相簿里选照片、视频（可多选），存进电脑的 `图片\StableConnect\来自手机`。不用给 App 读整个相册的权限 |
| 从电脑收照片 | 界面编辑器 ≡ 里加进来的文件：小图网格，点开放大（两指放大、左右滑、视频直接播）；照片、视频存进手机相册，别的文件存进“文件”App → 我的 iPhone → StableConnect。存好后从列表里去掉（电脑上的原文件不动） |

### 照片和视频

- 手机传来的默认存在 Windows“图片”文件夹里的 `StableConnect\来自手机`。
  **换地方**：界面编辑器左上角 ≡ → 最下面“电脑上的文件夹”，点“更改…”选一个文件夹（存在 `config.json` 的 `InboxFolder`），“恢复默认位置”改回来。同名文件自动加 (2)、(3)。
- **发到手机**：界面编辑器左上角 ≡ → 把照片、视频（别的文件也行）拖进去，或点“选择文件…”。**不复制文件**，只记下位置（`data\outbox.json`）；
  面板里能看到还没被手机取走的文件，× 是不发了（只从列表去掉，原文件不删）。
- **自动存进相册**：手机开着 StableConnect 时，电脑发来的照片、视频几秒内自动存进相册（“从电脑收照片”页面最上面可以关）。
  iPhone 不让 App 在后台一直运行，App 在后台或被关掉时存不了，下次打开马上补存。别的文件不自动存，在“从电脑收照片”里点。
- **新拍的照片自动传到电脑（测试）**：App 的设置页 → “照片” 打开开关（要给读相册的“完全访问”权限）。
  之后每次打开 App（或从后台切回来），把上次以后新拍的照片、视频传到电脑；从打开开关那一刻算起，以前的不传。
  iPhone 不让 App 在后台盯着相册，所以不打开 App 就不会传。
- 小图和放大预览是电脑用 Windows 资源管理器同样的缩略图做的；HEIC 要装了 HEIF 扩展才有预览（没有就显示图标，照样能存）。
- 大视频也可以传（不限大小，会先检查电脑硬盘够不够）；传到一半断了不会留下半个文件。
- **共享菜单**：在照片、文件等 App 里选好照片 / 视频 / 文件 → 共享 → StableConnect，直接传到电脑，传完自动关掉。
  第一次要在共享菜单那排 App 图标最右边点“更多”，把 StableConnect 打开（可以拖到前面）。
  它用主 App 存下的电脑地址和令牌，所以要先打开过一次 StableConnect App 并连上电脑。
  照片按原样传（iPhone 拍的一般是 HEIC，Windows 的“照片”App 要装 HEIF 扩展才能看）。
  它是 App 里的“共享扩展”（`ios/ShareExtension`），和 App 共用一个 App Group 文件夹放连接设置。用免费 Apple ID 时它要多占一个 App ID（每 7 天最多 10 个，只在第一次装时占）；
  SideStore / AltStore 如果提示超过 3 个 App 的上限，可以选“去掉扩展”（App 照常能用，只是共享菜单里没有 StableConnect）。

### 编辑主页（按钮的顺序、名字、图标、分组）

App 主页右上角的 ⊞ 按钮（或者长按任意一个按钮）进入"编辑主页"：

- 按住每行右边的 ≡ 上下拖动排序；按钮拖过分组标题，就换到那个分组里。
- 点按钮：改名字、换图标、删除。眼睛图标：隐藏 / 重新显示（隐藏的不会丢）。
- 底部"添加分组"、"添加按钮"（同一个功能可以放好几个）。右上角 ⋮ 里可以恢复默认布局。
- 点"保存"后布局存到电脑的 `data\layout.json`，**手机、iPad、界面编辑器都用这一份**，下次打开自动同步，不用重新打包 App。
- 电脑上新加的程序自动出现在"打开程序"分组（这个分组删掉后，新程序要在"添加按钮"里手动加）。
- 按钮能做的事只能从现有功能里选；要加新的功能（新的操作、新的电脑控制）需要改代码。

**界面编辑器**：左键点一下托盘图标（或右键菜单"打开界面编辑器"），直接进入"编辑主页"；在电脑上打开一个模拟的 iPhone / iPad / 电脑窗口，里面就是真正的 App，用鼠标操作（拖动 = 手指，Ctrl+拖 = 两指张合），改主页布局和在手机上一样。顶上的"实时画面设置"可以改实时画面的设置。
界面编辑器就在被遥控的电脑上，所以不传真实画面（自己看自己会无限套娃）：点“实时画面”看到的是和手机上一样的界面（顶部工具条、三个点、设置、分辨率菜单都能点），但画面是黑的；也不会自动进实时画面。左上角 ≡ 是“发到手机”（照片、视频、剪贴板文字），开着还是收起会记住。它自己从遥控器拿令牌，不用填。只在打开时占用资源（约 120 MB 内存、200 MB 显存），关掉就没了。

### 添加可以打开的程序

编辑 `config.json` 里的 `Apps`，然后重启遥控器（托盘菜单退出，再运行一次 `publish\remote\StableConnect.Remote.exe`）：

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
| GET | `/api/layout` | 主页布局（JSON）；没保存过返回 204 |
| PUT | `/api/layout` | 保存主页布局（JSON，`{"version":1,"sections":[...]}`，最大 256 KB） |
| DELETE | `/api/layout` | 恢复默认布局 |
| GET | `/api/update` | 电脑上备好的最新手机 App：`build`（第几版，0 = 还没有）、`title`、`size`、`url`（安装包下载地址：在家交给 AltStore 下载；在外面 App 自己下载后交给 SideStore） |
| POST | `/api/files/inbox?name=文件名` | 手机传文件到电脑（请求体就是文件内容，不限大小） |
| GET / PUT | `/api/files/folders` | 手机传来的存在哪 / 修改：JSON `{"inbox":"D:\\..."}`，空字符串 = 恢复默认 |
| POST | `/api/clipboard/phone` | 把一段文字发到手机剪贴板：JSON `{"text":"..."}`（只放在内存里；只有这台电脑自己能调）。手机从 `/api/status` 的 `clip` 知道有没有，再 `GET` 取、`DELETE /api/clipboard/phone/{id}` 去掉 |
| POST | `/api/files/outbox/add` | 把电脑上的文件加进“发到手机”列表：JSON `{"paths":["D:\\a.jpg"]}`（不复制；只有这台电脑自己能调） |
| GET | `/api/files/outbox` | 等手机来取的文件：`id`、`name`、`size`、`time`、`kind`（image / video / other） |
| GET | `/api/files/outbox/{id}` | 下载一个（支持断点 Range，视频可以边下边播） |
| GET | `/api/files/outbox/{id}/thumb?size=300` | 预览图（JPEG，最长边 64～2048） |
| DELETE | `/api/files/outbox/{id}` | 从列表里去掉（原文件不删）；`DELETE /api/files/outbox` = 清空 |
| POST | `/api/files/open` | 在电脑上打开“手机传来的”文件夹 |
| GET | `/dl/下载密钥/文件名` | 下载手机 App 安装包（不用令牌，用 config.json 里的 `DownloadKey`） |

## 实时画面（看 + 操作）

手机 App 的“实时画面”或网页里的“开始看”：电脑用显卡抓屏、显卡压缩成 H.264（NVENC），通过 WebRTC 经 Tailscale 直接传到手机，延迟很低。手机 App 里还能直接操作电脑。

**看哪块屏幕**（工具栏的“屏幕和分辨率”按钮）：

- **虚拟屏幕**（默认）：电脑多出一块专门给手机用的屏幕，分辨率由手机定；不看了 30 秒后自动关掉。
  - 分辨率方案：本机（手机自己的分辨率）、720p / 900p / 1080p / 2K / 4K、16:10 几档。方案按横屏写，竖屏时自动对调。
    **点实时画面顶部左边的分辨率**（比如“1179×2556 ▾”）就能直接切换方案。
    设置里“保存新方案…”可以存自己的方案（宽高、名字、缩放）；“删除方案”后每个方案后面有 ×，默认的几档也能删，“恢复默认方案”找回来。
  - 改缩放后电脑的运行记录会写“已生效”或“Windows 现在还是 X%”，方便查缩放没变的原因。
  - 方向：打开“跟随手机方向”，手机横过来电脑屏幕就变成横的分辨率，竖过来就变成竖的（真的改分辨率，不只是旋转画面）；关掉后可以手动选横屏 / 竖屏。
  - 换成表里已有的尺寸约 1 秒；第一次用某个新尺寸要等约 5 秒（电脑要重启虚拟屏幕驱动）。
  - **窗口都挪到虚拟屏幕**（默认开）：看的时候把电脑上打开的窗口都挪到虚拟屏幕里（之后新开的窗口每秒检查一次，也挪过去），电脑的显示器不关、主屏不动；
    退出实时画面、App 切到后台或被划掉时，窗口马上回到原来的屏幕和位置（最大化 / 最小化的保持原样），虚拟屏幕也马上关掉；
    只是网络闪断的话等 5 秒再放回（这几秒内重连就接着用）。以管理员身份运行的窗口（比如任务管理器）挪不动。
    虚拟屏幕上默认没有任务栏；想要的话在 Windows 设置 → 个性化 → 任务栏 → 任务栏行为里打开“在所有显示器上显示任务栏”。
  - 缩放（Windows 的 100% / 125% / 150%…，决定电脑上字和按钮有多大）：“自动”= Windows 推荐值。能选的最大档位由 Windows 按屏幕大小决定（比如手机竖屏大小的虚拟屏最多 175%）。
- **电脑主屏**：直接看主显示器（网页版只能看主屏）。App 里可以临时改主屏的**分辨率**（从显示器支持的列表里选）和**缩放**；
  停止看画面约 5 秒后、或者关掉遥控器时，自动改回原样。分辨率用的是“临时切换”，电脑重启也会回到原来的；
  缩放改了 Windows 会记住，所以改之前遥控器把原样记在 `data\main-display.json`，万一遥控器被强行关掉，下次启动时先恢复。

**操作方式**（工具栏的手指 / 鼠标按钮切换）：

- **直接触控**（像平板）：点哪里就是哪里；拖动、双指缩放、滑动滚动都由 Windows 当触摸屏处理，长按 = 右键。
- **鼠标**（手机当触控板）：一指滑动移动光标，轻点 = 左键，两指轻点 = 右键，两指滑动 = 滚动，点一下再按住拖 = 拖动，两指张合 = 放大手机上的画面。
  - **模拟指针**：指针直接画在手机上，滑动时没有延迟，抬手或点击时电脑鼠标才跳过去；这时视频里不再带电脑的鼠标（不会看到两个指针）。
  - **滚动滑块**（可关）：屏幕边上的细竖条。按住往上 / 往下推就一直滚，推得越远滚得越快，松手弹回中间、停止滚动（往上推 = 和手指往上滑一样）。
    设置里可以勾“反向滚动”、放左边或右边、调上下位置和大小。
  - **指针大小**：模拟指针打开时，设置里可以调 0.5×–3×。
  - **指针速度 / 滚动速度**：设置里两个滑块，0.25×–3×。
- 设置面板往下拉或点面板外面就关掉。设置（画质、看哪块屏幕、操作方式、速度…）存在电脑上（`data\prefs-live.json`），换手机 / 平板也一样；在“编辑主页”顶部也能直接改。
- **记住实时画面**（默认开）：上次关 App 时停在实时画面，下次打开 App 直接进去。
- 画面意外中断（比如显示器插拔）时电脑会自动重新开始抓屏，1 分钟内断超过 3 次才放弃。
- **键盘**：工具栏的键盘按钮。用手机输入法打字（中文也可以），还有 Esc、Tab、方向键、Ctrl / Alt / Shift / Win、复制粘贴等按键。
- 限制：以管理员身份运行的窗口（比如任务管理器）收不到手机的操作，这是 Windows 的安全规定（遥控器是普通权限）。

**电脑端准备**：

- `tools\ffmpeg\ffmpeg.exe`：较新的 FFmpeg，要带 ddagrab、gfxcapture 和 h264_nvenc（文件很大，不提交到仓库）。
- 虚拟屏幕驱动：开源的 [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver)（MIT，SignPath 签名）。下载 Driver Only 压缩包解压后，以管理员身份运行
  `tools\VirtualDisplay\install.ps1 -DriverDir <解压出的 x64 文件夹>`。它会：把驱动的签名证书加进“受信任的发布者”、建一个 Root\MttVDD 显示设备、准备 `C:\VirtualDisplayDriver\vdd_settings.xml`、
  注册计划任务“StableConnect 虚拟屏幕”（遥控器是普通权限，开关 / 重启虚拟屏幕交给这个任务，它只认 on / off 两个词）。卸载用 `tools\VirtualDisplay\uninstall.ps1`。

**技术细节**：

- 接口：`POST /api/stream/offer?fps=60&mbps=12[&virtual=1][&w=1920&h=1080][&scale=150][&solo=1][&cursor=0]`（solo=1 把窗口挪到虚拟屏幕，cursor=0 视频里不画鼠标），请求体 `{"sdp": "..."}`，返回电脑的 answer（不带 virtual 时 w/h/scale 是主屏的临时设置，不填 = 原样）；`POST /api/stream/stop` 停止；`GET /api/stream/info` 看虚拟屏幕驱动装没装、主屏现在 / 原来的分辨率和缩放、支持的分辨率。
- 缩放用的是 Windows 设置页自己用的未公开接口（DisplayConfig 的 -3 / -4 类型，见 `DisplayScale.cs`），不需要管理员权限。
- 操作和换分辨率走 WebRTC 数据通道（JSON 小消息，格式见 `InputInjector.cs` 开头的注释），和视频一样加密。设环境变量 `SC_DEBUG_INPUT=1` 会把收到的操作打印出来（排查用，平时别开：打的字也会显示出来）。
- 视频的 UDP 端口只开在 Tailscale 地址上，防火墙规则“StableConnect 实时画面 (UDP)”只允许 100.64.0.0/10。
- 视频用 FLV 格式从 FFmpeg 读出（每帧一到就发，不用等下一帧来分割）。
- `GET/PUT /api/prefs/{名字}`：App 的设置（名字只能是小写字母，JSON 对象，最大 64 KB，存在 `data\prefs-名字.json`；没有时 GET 返回 204）。
- 同一时间只能一个人看；App 每秒发一个心跳（`{"t":"hb"}`），电脑 4 秒收不到就马上停止并收拾（老版本 App 不发心跳，要等 WebRTC 自己发现断线，约 20 秒）；
  App 自己退出时发 `{"t":"bye"}` 并调用 `POST /api/stream/stop?now=1`；遥控器退出时会关掉虚拟屏幕。
- 开发时可以在电脑上测试手机端代码：`flutter run -d windows -t tool/live_preview.dart --dart-define=TOKEN=...`

## 电脑上的手机模拟器（开发用）

（打包好的版本就是托盘菜单里的"界面编辑器"。下面是开发时用的、能热重载的版本。）

在 `app` 目录运行 `flutter run -d windows -t tool/simulator.dart`：在电脑上跑真正的 App，但让它以为自己在
iPhone 16 Pro / iPad Pro 11" / 另一台电脑的窗口里（屏幕大小、像素密度、刘海安全区、横竖屏、软键盘都模拟出来），改界面后按 `r` 热重载马上看到效果。

- 鼠标在手机屏幕上会变成手指：拖动 = 一指，Ctrl + 拖 = 两指张合，Shift + 拖 = 两指一起滑，滚轮照常滚。
- App 锁定方向时，模拟的 iPhone 会跟着转；iPad 和真机一样不听锁定（支持分屏的 iPad App 锁不住方向）。
- 输入框获得焦点时弹出一块假键盘（只占位置），打字用电脑键盘。
- 第一次打开时，如果 App 里还没填令牌，会自动从本机遥控器的 `data\config.json` 读（只在本机内部传，不显示）。

## 已知限制

- **必须在你登录 Windows 之后运行**，不能做成系统服务。服务运行在一个看不见的独立会话里，锁屏、剪贴板、截图都会失效。
- 开机自启是"登录后自动运行"：电脑开机后停在登录界面时，遥控器还没运行。
- 电脑睡眠或关机后，手机无法唤醒它。
- 在 http 网页里，Safari 不允许网页直接写入手机剪贴板。所以"读取电脑剪贴板"后需要长按文字复制；用快捷指令没有这个限制。

## 手机 App（iPhone）

`app/` 是用 Flutter 写的原生 App，功能和网页版一样，连接的是同一个电脑端遥控器。

- **编译**：没有 Mac，所以每次把代码推到 GitHub，GitHub 的苹果电脑会自动编译出安装包（`.github/workflows/ios.yml`）。在仓库的 Actions 页面打开最新一次运行，下载 `StableConnect-ipa`，解压得到 `StableConnect.ipa`。
  更省事：在项目文件夹运行 `powershell -ExecutionPolicy Bypass -File .\tools\ios-build.ps1`，会显示编译进度条，成功后自动把 ipa 下载到 `publish\ios\StableConnect.ipa`（加 `-Start` 是手动开始一次新编译）。
- **安装和续签**：在家用 AltStore + 电脑上的 AltServer（自动续签、点一下就装）；在外面用 SideStore（AltStore 的社区分支，不需要 AltServer）。两个都装着。
  第一次用电脑上的 iloader（https://iloader.app ，要苹果官网版 iTunes）通过数据线把 SideStore（iOS 26.5 以后用 Nightly）装进手机。
  SideStore 本来配的 LocalDevVPN 已经被苹果从 App Store 下架，改用 WireGuard（美区 App Store）：SideStore → 设置 → User Customizations → EMPROXY & WIREGUARD →
  Export WireGuard Config 导入 WireGuard，同一处打开 “EMProxy (WireGuard) Server”，按提示重启 SideStore（以后 SideStore 每次启动会自动开这个小代理）。
  这条 WireGuard 只连手机自己（10.7.0.1 → 127.0.0.1），不经过外面的服务器。
  之后安装、续签都在手机上完成：**必须先在 WireGuard 里打开 SideStore 那条**，而且要连着某个 Wi-Fi（只开流量不行）。
  iPhone 同一时间只能开一个 VPN，开 WireGuard 时 Tailscale 会断开，装完 / 续签完再切回 Tailscale；所以 Tailscale 一直开着时 SideStore 不会在后台自动续签，要每周手动续一次（SideStore → My Apps → 点 App 旁边的“几 DAYS”）。
  免费 Apple ID 签的 App 7 天过期，最多同时 3 个（SideStore 自己算一个），每 7 天最多注册 10 个 App ID。配对文件（iloader 装 SideStore 时自动放好）在系统更新后可能失效，失效了用 iloader 重新放一次。
  在家用的 AltStore + AltServer：
  这台电脑自带的 Bonjour（3.0.0.10）一启动就崩溃，AltStore 因此找不到 AltServer。解决办法是 `tools/AltServerLauncher`：它先启动 iTunes 安装包里的新版 Bonjour（`mDNSResponderDLL.dll`），在 127.0.0.1:5354 上把旧版连接转过去，再重启 Apple Mobile Device Service（让它也用上新版 Bonjour，才能在 Wi-Fi 上找到 iPhone），最后启动 AltServer。注意要装苹果官网版 iTunes，商店版 iTunes 会卸掉电脑上的 Apple Mobile Device Support。部署在 `H:\H-Program\AltServer\StableConnect\`，由计划任务“StableConnect AltServer”在登录时以管理员身份运行，日志是旁边的 `launcher.log`。
- **自动更新（平时用这个）**：（Tailscale 管理页面 → DNS → HTTPS Certificates 打开时，遥控器会用 `tailscale serve` 在 `https://电脑名.xxx.ts.net:18766/dl/` 只开放安装包下载，仍然只有自己 Tailscale 里的设备能访问；没开就用普通 http 地址，App 自己下载，两种都行。）遥控器每 5 分钟（云端正在打包、或者没连上 GitHub 时每 30 秒）用 GitHub 命令行（`gh`，这台电脑已登录）查一次有没有新打包好的安装包，有就自动下载到 `publish\remote\data\updates\`（打包完到电脑备好大约要几分钟，下载一次要 3 分钟左右；只留最新一个，运行记录里会写“App 更新：第 N 版已备好”）。手机打开 App 时问电脑（接口 `/api/update`），发现比自己新，主页顶上就出现“有新版本”。在家点“AltStore”：把下载地址交给 AltStore，它自己从电脑下载、安装（要 https 地址）。在外面点“SideStore”：App 先通过 Tailscale 把安装包下载到手机，再弹出“用其他 App 打开”，选 SideStore；SideStore 问要不要安装时，先去 WireGuard 打开 SideStore 那条，再回来点安装。
  不能像以前那样直接把网址交给 SideStore 下载：它开始安装前就要求 WireGuard 已经连上，这时 Tailscale 断了，电脑上的安装包就下载不到了。
  下载安装包时带不了令牌，所以下载地址 `/dl/下载密钥/文件名` 用配置文件里单独的 `DownloadKey`（自动生成），它只能下载安装包，不能遥控电脑。版本号就是 GitHub 打包的次数，App 的设置页最下面能看到自己是第几版；自己电脑上编译的开发版（包括界面编辑器）不提示更新。
  配置文件里的 `UpdateRepo` 留空即可（自动用项目文件夹对应的 GitHub 仓库）。
- **在 AltStore 的"来源"里更新**：打包时 `app/tool/make_source.py` 顺便生成来源信息 `source.json`。两个地址，内容一样，加一个就行：
  - 电脑上的（平时用）：App 设置页最下面点"添加到 AltStore 来源"。地址是 `https://电脑名.xxx.ts.net:18766/dl/下载密钥/source.json`，要开着 Tailscale。
  - 公开的：`https://github.com/fatassasin/StableConnect/releases/latest/download/source.json`，不用 Tailscale，但国内不走代理时 GitHub 的文件服务器常连不上。每次打包自动发到 GitHub Releases，谁都能下载。
  添加后要先在来源页里装一次 Reach，AltStore 才会把它和来源对上，以后新版出现在 My Apps 里。安装这一步还是要 AltServer（或 AltStore 设置里的 Remote AltServer）。
- **电脑端也能下载安装包**：网页遥控器里有“下载 iPhone 安装包”按钮（接口 `/api/ipa`），把电脑上备好的最新安装包（没有就用 `publish\ios\StableConnect.ipa`）发到手机，再用 SideStore 打开安装。
- **第一次打开**：填电脑的 Tailscale 地址、端口 18765、令牌（在电脑的 `data\config.json` 里），点“测试连接”再保存。令牌存在 iPhone 钥匙串里。

## 项目结构

```
app/                Flutter 手机 App
  lib/api.dart        调用电脑端接口
  lib/settings.dart   保存连接设置（钥匙串）
  lib/screens/        主界面、设置页、看屏幕、传照片（photos_screen.dart）
  lib/layout/         主页布局（数据 + 编辑页）
  tool/simulator.dart 电脑上的手机模拟器 = 界面编辑器
  lib/share_bridge.dart 把连接设置交给共享扩展
  ios/ShareExtension/ 系统“共享”菜单里的 StableConnect（Swift）
  tool/send_panel.dart 界面编辑器左上角 ≡ 的“发到手机”
  tool/smoke_test.dart  只读冒烟测试：dart run tool/smoke_test.dart <config.json 路径>
.github/workflows/ios.yml  云端编译 iOS 安装包
src/StableConnect.Remote/
  Program.cs       启动、监听地址、令牌检查、所有接口
  Tray.cs          托盘图标和菜单、运行记录窗口、开机自启、打开界面编辑器
  Logger.cs        运行记录（内存 + data/logs）
  PcActions.cs     具体操作：锁屏、按键、剪贴板、截图、状态（调用 Windows 系统接口）
  AppConfig.cs     读写 data/config.json，生成和校验令牌
  PhoneFiles.cs    手机 ↔ 电脑传照片、视频
  wwwroot/index.html  手机上看到的网页
tools/install-remote.ps1  安装 / 更新遥控器和界面编辑器，设开机自启
```
