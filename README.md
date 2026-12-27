# DroidDeck

在 Mac 上调试 Android 设备的原生 SwiftUI 应用。可以用键鼠操作手机，在 Finder 和手机之间拖放文件，也能从 MCP 客户端通过 UIAutomator2 操作当前设备。

**macOS 14+** · **Apple Silicon** · **SwiftUI** · **ADB + scrcpy 5.1**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/overview-dark.png">
  <img src="images/overview-light.png" alt="DroidDeck 设备概览，展示设备信息、截图、录屏、交互投屏、前台应用和设备按键" width="100%">
</picture>

## 界面预览

截图使用模拟设备和示例数据。点击「浅色」或「深色」查看对应的高清原图。

<table>
  <tr>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/files-dark.png">
        <img src="images/files-light.png" alt="SD 卡的 Pictures 目录中已选中两张照片，可直接下载或拖到 Finder" width="100%">
      </picture><br>
      <strong>文件管理</strong> · 从 SD 卡批量下载照片　<a href="images/files-light.png">浅色</a> / <a href="images/files-dark.png">深色</a>
    </td>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/mcp-dark.png">
        <img src="images/mcp-light.png" alt="MCP 工具列表中选中局部截屏选框，右侧显示调用示例和输入参数" width="100%">
      </picture><br>
      <strong>MCP 能力</strong> · 查看三指截屏选框示例　<a href="images/mcp-light.png">浅色</a> / <a href="images/mcp-dark.png">深色</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/apps-dark.png">
        <img src="images/apps-light.png" alt="按应用名称或包名搜索，查看前台应用、导出安装包和打开私有目录" width="100%">
      </picture><br>
      <strong>应用管理</strong> · 查找应用并导出安装包　<a href="images/apps-light.png">浅色</a> / <a href="images/apps-dark.png">深色</a>
    </td>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/logs-dark.png">
        <img src="images/logs-light.png" alt="按级别查看应用导出照片时的日志，橙色高亮同名文件警告" width="100%">
      </picture><br>
      <strong>设备日志</strong> · 筛选 Logcat 记录　<a href="images/logs-light.png">浅色</a> / <a href="images/logs-dark.png">深色</a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/properties-dark.png">
        <img src="images/properties-light.png" alt="系统属性列表用锁和铅笔图标区分只读属性与可编辑属性" width="100%">
      </picture><br>
      <strong>系统属性</strong> · 查看只读和可编辑属性　<a href="images/properties-light.png">浅色</a> / <a href="images/properties-dark.png">深色</a>
    </td>
    <td width="50%" valign="top">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="images/settings-dark.png">
        <img src="images/settings-light.png" alt="偏好设置中的 MCP 服务地址、文件保存目录、投屏与录屏选项" width="100%">
      </picture><br>
      <strong>偏好设置</strong> · 复制 MCP 配置　<a href="images/settings-light.png">浅色</a> / <a href="images/settings-dark.png">深色</a>
    </td>
  </tr>
</table>

## 功能

| 页面 | 可以做什么 |
| --- | --- |
| 设备概览 | 切换 USB、无线设备或模拟器，查看 Android 版本、分辨率和电量，复制包名与完整 Activity 名 |
| 截图与录屏 | 保存原始分辨率 PNG 和 MP4，预览本地文件，在 Finder 中定位，按需录制设备内部声音 |
| 交互投屏 | 在独立的 scrcpy 窗口中用键鼠控制设备，设置视频最长边和 USB 投屏时保持唤醒 |
| 应用管理 | 按名称或包名搜索第三方或全部应用，安装 APK，导出原始 APK 或完整分包，启动或强制停止应用，打开私有目录 |
| 文件管理 | 在内部存储、可移除 SD 卡与 Mac 间批量传输，预览、复制、移动和整理文件，导出可调试应用的数据 |
| UIAutomator2 MCP | 随应用运行，支持应用启停、控件定位、自动等待、弹窗处理、文本与按键输入、拖拽、多指滑动和可选的 ADB Shell |
| 系统属性 | 搜索 `getprop` 结果，确认后用 `setprop` 写入并回读验证 |
| 设备日志 | 查看最近 800 条 Logcat 记录，按级别和关键词筛选，自动刷新并导出文本 |

## 快速开始

已有应用包时，解压后打开 `DroidDeck.app`。应用内含 ADB、scrcpy 和 UIAutomator2 设备端组件，无需安装 Python。要自行编译，请先看[从源码构建](#从源码构建)。

### 连接设备

- **USB**　开启手机的开发者选项和 USB 调试，使用可传输数据的数据线连接 Mac。解锁手机，在授权弹窗中允许调试。
- **无线连接**　让手机和 Mac 接入同一网络，在手机开发者选项中开启「无线调试」，按 `⌘ K`。USB 调试已授权时会自动填入 Wi-Fi IP，没插线时可手动输入 IP 或点「填入上次 IP」。地址只在本次运行期间保留。
- **自动获取端口**　窗口打开期间，DroidDeck 会读取设备报告的端口，并定期通过 ADB 的 mDNS 服务发现匹配同一 IP 的端口。如果网络不允许发现服务，可以手动填写或粘贴 `IP:端口`。手动填写的端口会保留，点「恢复自动获取端口」可继续自动匹配。旧版 TCP 调试请填写实际启用的端口，例如 `5555`。
- **首次配对**　Android 11 及以上，在手机「无线调试」中选择「使用配对码配对设备」。在 Mac 上切换到「首次配对」，保持手机弹窗打开，等待配对端口填入后输入六位配对码。若需手填，配对端口看手机弹窗，连接端口看「无线调试」主页。
- **多设备**　从右上角选择目标设备。录屏、投屏或文件导出期间会锁定选择，结束操作后即可切换。

### 常用快捷键

| 快捷键 | 操作 |
| --- | --- |
| `⇧ ⌘ S` | 保存截图 |
| `⇧ ⌘ R` | 开始或停止录屏 |
| `⇧ ⌘ M` | 打开或结束交互投屏 |
| `⌘ R` | 刷新设备 |
| `⌘ K` | 无线连接 |
| `⌘ ,` | 偏好设置 |

截图和录屏默认保存在 `~/Movies/DroidDeck/`。更改保存目录后，已有文件会留在原处。录屏默认关闭声音，设备支持时可在偏好设置中开启。

### 导出安装包

在「应用管理」中搜索应用名称或包名，点该行的「导出安装包」，选择 Mac 上的保存位置。查找系统应用时先切换到「全部应用」。

列表先显示包名，再补上当前 Android 用户的本地化应用名称。DroidDeck 会通过 ADB 临时运行随包提供的只读查询程序，读取后清理，无需在手机上安装应用。没有独立名称或系统限制查询时仍显示包名。同名应用可通过包名区分，启动、停止和导出均按包名操作。

- 单个 APK 以原始文件保存。拆分安装的应用会将基础包和本机已安装的所有分包一起保存为 ZIP，保留各自的文件名。导出只包含安装包，不包含账号、设置和其他用户数据。
- 如需在兼容设备上安装拆分应用，将 ZIP 解压到空文件夹，在该目录用 `adb install-multiple ./*.apk` 一起安装。分包可能针对当前手机的处理器架构、语言和屏幕密度，换机后可能不适用。
- 导出中可点窗口顶部的取消按钮。取消或传输失败会保留目标位置已有的文件。成功后可直接在 Finder 中查看。

### 管理手机文件

「文件管理」默认进入 `/sdcard`。它通常对应手机的内部共享存储。设备挂载可访问的外置卡后，可在顶部切到「SD 卡」。插拔卡后点击路径栏的刷新按钮更新卷列表与可用空间。Android 对部分目录有访问限制。

- 从 Finder 拖入文件或文件夹，放在文件夹上可直接传入该目录。也可以在 Finder 复制，在设备文件列表按 `⌘ V` 上传。
- 按住 `⌘` 或 `⇧` 多选，拖到 Finder 或点击「下载」。共享存储中的目录会保留原有结构。上传和下载按钮遇到重名会追加 ` (2)` 等序号。
- 在设备内用 `⌘ C` 复制、`⌘ X` 剪切、`⌘ V` 粘贴。可在内部存储和 SD 卡间复制，移动限同一存储卷。删除需要确认，确认后无法撤销。
- 双击打开文件夹，按 `⌘ ↑` 回到上一级。点路径中的任意层级或用「常用目录」跳转。用 `⇧ ⌘ G` 输入完整路径，`⇧ ⌘ N` 新建目录，`⇧ ⌘ .` 切换隐藏文件。
- 点击表头按名称、大小、修改时间排序。在当前目录按 `⌘ F` 搜索。选中文件后按空格使用快速查看，预览需要先下载临时副本。

传输进度与取消按钮在列表下方。批量任务取消时会保留已经完成的项目。传输时检查目录结构和文件大小，跳过直接操作符号链接。连接中断时若有残留的 `.DroidDeck-*.partial` 暂存目录，可在确认任务结束后清理。

### 连接 UIAutomator2 MCP

打开 DroidDeck 即可连接，退出时服务一起关闭。应用不会添加登录项。没有连接手机时仍可握手、获取工具列表和列举设备。在左侧点击 MCP 状态可查看地址、复制配置、改端口或临时暂停本次运行的服务。

支持 [Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) 的客户端可直接填写 `http://127.0.0.1:17890/mcp`。使用 Codex 时，将下面的配置加入 `~/.codex/config.toml`。如果已经存在同名配置，请更新原有条目。

```toml
[mcp_servers.uiautomator2]
url = "http://127.0.0.1:17890/mcp"
```

在侧栏打开 **MCP 能力**，或点击偏好设置里的 **能力列表**，即可查看全部 **57 个工具**。可以按中文说明、英文工具名或参数搜索，按分类和只读属性筛选，复制工具名、`tools/call` 参数示例或输入 Schema。浏览列表无需连接手机，复制示例不会执行操作。

更多用法见 [MCP 操作指南](MCP.md)。建议先调用 `list_devices` 确认标为 `selected` 的设备。其他工具可传入 `serial` 锁定目标，与界面所选设备不一致时会拒绝执行。

| 用途 | 工具 |
| --- | --- |
| 设备与应用 | `list_devices`、`device_info`、`current_app`、`screenshot`、`app_start`、`app_stop`、`app_wait` |
| 定位与等待 | `dump_hierarchy`、`find_element`、`find_elements`、`count_elements`、`element_exists`、`wait_for_element`、`wait_until_gone` |
| 点击与拖拽 | `click_element`、`long_click_element`、`click_if_exists`、`click`、`double_click`、`drag`、`drag_to` |
| 滑动与缩放 | `swipe`、`swipe_points`、`multi_swipe`、`pinch_in`、`pinch_out`、`scroll`、`scroll_to`、`fling` |
| 分步触控 | `touch_down`、`touch_move`、`touch_up` |
| 多指长按与局部截屏 | `multi_long_press`、`select_screenshot_region` |
| 输入与剪贴板 | `set_text`、`append_text`、`insert_text`、`editor_action`、`get_clipboard`、`set_clipboard`、`paste_clipboard` |
| 按键与系统 | `press`、`press_keycode`、`key_combination`、`open_notification`、`open_quick_settings`、`screen_on`、`screen_off`、`set_orientation`、`freeze_rotation`、`get_toast` |
| ADB 调试 | [`adb_shell`](MCP.md#adb-shell)（默认开启，可在偏好设置中关闭） |
| 弹窗与界面变化 | `watch_popup`、`watch_ui`、`wait_for_change`、`list_watchers`、`stop_watcher` |

**ADB Shell 默认开启。** 运行 MCP 时，本机程序可以通过 `adb_shell` 在当前 Android 设备上执行命令，包括修改设置和删除文件。可在「偏好设置」或工具详情页关闭，切换设备或重启后仍保留选择。

控件可用文字、资源 ID、包名、正则表达式、父子或兄弟关系和状态组合定位，也可以按原始 UI 层级使用 XPath。弹窗自动点击需要显式注册，默认 30 秒内只触发一次。在 MCP 设置中可停止全部监听。暂停 MCP、切换设备或退出应用会清除规则。

#### 多指滑动和缩放

先用 `device_info` 查看当前方向的 `displayWidth` 和 `displayHeight`。坐标以手机屏幕左上角为原点，默认使用像素。传入 `"unit":"percent"` 可用 0–100 的百分比坐标。以下是 1080 × 1920 屏幕上三指同时上滑的 `tools/call` 参数。

```json
{
  "name": "multi_swipe",
  "arguments": {
    "paths": [
      [{"x": 270, "y": 1400}, {"x": 270, "y": 600}],
      [{"x": 540, "y": 1400}, {"x": 540, "y": 600}],
      [{"x": 810, "y": 1400}, {"x": 810, "y": 600}]
    ],
    "durationMs": 400
  }
}
```

- `multi_swipe` 支持 2–10 根手指。每根手指各有一条轨迹，包含 2–32 个点，起点不能重合。所有手指一起按下、一起抬起，各自的路径按段平分时间。要模拟旋转，可给两根手指分别传入一串圆弧上的点。
- `multi_long_press` 同时按住 2–10 个坐标，期间保持静止。小米手机启用三指长按局部截屏后，可以直接用 `select_screenshot_region` 在系统截屏界面拖出一个选框。详见 [三指长按与划框示例](MCP.md#三指长按与局部截屏)。
- `swipe_points` 用一根手指连续经过多个点，参数为 `{"points":[{"x":120,"y":600},{"x":360,"y":300},{"x":600,"y":600}]}`。单指直线滑动仍可使用 `swipe`。
- `pinch_in` 合拢双指，`pinch_out` 分开双指。可以传入控件选择条件，如 `{"resourceId":"com.example:id/photo","percent":70}`。省略选择条件时作用于首个匹配的根控件。`percent` 取 1–100，默认 80。

滑动的 `durationMs` 是移动阶段的目标时长，默认 300，范围 10–5000 毫秒。实际时长会受设备和采样间隔影响。三指及以上滑动、双指折线、短距离双指滑动和带 `holdMs` 的多指滑动使用临时的 scrcpy 触控连接，不打开投屏窗口。多指静止长按优先使用 Android 的临时测试触屏。设备需要允许调试输入，应用能识别的手指数取决于设备和目标应用。可在操作后用 `screenshot` 确认效果。

**请仅在可信的 Mac 和网络环境中使用。** Mac 端只监听本机回环地址，校验 Host 和 Origin，无需密钥，本机进程可以读取屏幕并控制设备。首次使用需要 UIAutomator2 的工具时，DroidDeck 会尝试复用手机已有服务，或通过 ADB 在手机上临时运行内置的 `u2.jar`。该组件的 TCP 9008 端口可能被同一网络中的其他设备访问。普通调用结束即移除临时 ADB 转发。分步触控在抬起或超时时释放连接，按住时间最多 10 秒。由 DroidDeck 启动的手机端代理会在空闲 15 秒、切换设备、暂停服务或退出应用时停止。

### 导出调试应用的数据

1. 在手机上打开目标应用，在「设备概览」中核对前台包名。
2. 点击「浏览私有目录」，或从「应用管理」直接选择对应包名。
3. 进入 `files`、`databases` 或 `shared_prefs` 等目录，点击导出按钮并选择 Mac 上的保存位置。

私有目录通过 Android 的 `run-as` 访问。应用必须允许调试，设备也必须支持该命令。遇到 `package not debuggable` 时，请使用可调试构建。普通照片、下载文件和视频可从「共享存储」浏览。

## 从源码构建

需要 Apple Silicon Mac、macOS 14 或更高版本，以及 Xcode 或带 Swift 编译器的 Command Line Tools。项目使用 shell 脚本构建。本地试用采用临时签名，无需 Apple 开发者账号。

1. 在终端进入项目根目录。首次使用开发工具时运行 `xcode-select --install`。
2. 从 [scrcpy 的官方发布页](https://github.com/Genymobile/scrcpy/releases) 获取 **v5.1 的 macOS aarch64 发行包**。将完整目录解压至项目根目录，保留其中的 ADB、服务端、图标和许可文件。仓库不跟踪这份第三方二进制目录。
3. 确认目录位置后构建并启动。

```bash
ls scrcpy-macos-aarch64-v5.1/{adb,scrcpy,scrcpy-server}
./build.sh
open dist/DroidDeck.app
```

本地 ZIP 位于 `dist/DroidDeck-local-arm64.zip`。如需 Developer ID 签名和 Apple 公证，参见[发布指南](PACKAGING.md)。

### 测试

```bash
./test.sh
```

默认使用模拟 ADB，覆盖设备识别、无线端口发现、应用名称与搜索、安装包导出、属性读写、私有目录导出、批量传输、路径校验、取消清理、MCP 握手、工具调用和启停。自动化测试使用开发工具附带的 `/usr/bin/python3` 模拟 UIAutomator2 HTTP 服务和 scrcpy 触控连接，检查 XPath、等待、弹窗撤销、输入法回执、触点顺序和中途取消。安装 FFmpeg 后还会运行截图、视频保存和投屏进程测试。

要验证真实设备，先将手机切到可以截图的测试页面，再运行以下命令。测试会用固定文本检查 Shell 的管道、错误输出和退出码，读取前台应用与系统属性，尝试列出前台应用私有目录，截取一张图片并录制约 6 秒视频。临时文件随测试目录清理。

```bash
./test.sh --device
```

连接多台设备时，可使用 `ANDROID_SERIAL=emulator-5554 ./test.sh --device` 指定目标。请替换为实际序列号。

## 常见问题

**为什么看不到手机？**
先在手机上确认调试授权，再按 `⌘ R`。在源码目录中运行 `./scrcpy-macos-aarch64-v5.1/adb devices -l` 可进一步区分未授权、离线和未检测到设备。

**为什么某些系统属性无法修改？**
DroidDeck 禁止写入 `ro.*` 和 `ctl.*`。其他属性是否可写取决于设备权限。修改前请记录原值，尤其是重启后可能保留的 `persist.*` 属性。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| [Sources/DroidDeck](Sources/DroidDeck) | SwiftUI 页面、设备状态、ADB 客户端和 scrcpy 进程管理 |
| [Sources/Android/AppLabels.java](Sources/Android/AppLabels.java) | 安卓端应用名称查询程序。普通构建直接使用 `Resources/app-labels.dex`。修改后使用 JDK 17、Android SDK 35 和 Build Tools 35.0.0，设置 `ANDROID_HOME` 后运行 `Scripts/build-app-labels.sh` 重建 |
| [Resources](Resources) · [Scripts](Scripts) | 应用元数据、图标生成和编译脚本 |
| [Tests/DroidDeckTests](Tests/DroidDeckTests) | 模拟设备与真机测试 |
| [build](build) | 可公开的签名模板与 entitlements，真实配置仅保留在本机 |

## 第三方组件

DroidDeck 使用 [scrcpy](https://github.com/Genymobile/scrcpy)、Android Debug Bridge 和 [UIAutomator2](https://github.com/openatx/uiautomator2)。内置的 [Android 设备端组件](https://github.com/openatx/android-uiautomator-server-jar) 来源、版本及校验值见 [Resources/uiautomator2](Resources/uiautomator2/README.md)。打包时会检查组件完整性并复制许可文件，可在「偏好设置 → 开源许可」中查看。
