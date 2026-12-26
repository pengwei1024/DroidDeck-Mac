# DroidDeck

在 Mac 上调试 Android 设备的原生 SwiftUI 应用。可以用键鼠操作手机，在 Finder 和手机之间拖放文件，也能从 MCP 客户端通过 UIAutomator2 操作当前设备。

**macOS 14+** · **Apple Silicon** · **SwiftUI** · **ADB + scrcpy 5.1**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/overview-dark.png">
  <img src="images/overview-light.png" alt="DroidDeck 设备概览，展示设备信息、截图、录屏、交互投屏、前台应用和设备按键" width="100%">
</picture>

*预览使用模拟设备和示例包名。*

## 功能

| 页面 | 可以做什么 |
| --- | --- |
| 设备概览 | 切换 USB、无线设备或模拟器，查看 Android 版本、分辨率和电量，复制包名与完整 Activity 名 |
| 截图与录屏 | 保存原始分辨率 PNG 和 MP4，预览本地文件，在 Finder 中定位，按需录制设备内部声音 |
| 交互投屏 | 在独立的 scrcpy 窗口中用键鼠控制设备，设置视频最长边和 USB 投屏时保持唤醒 |
| 应用管理 | 搜索第三方或全部应用，安装 APK，启动或强制停止应用，打开私有目录 |
| 文件管理 | 在内部存储、可移除 SD 卡与 Mac 间批量传输，预览、复制、移动和整理文件，导出可调试应用的数据 |
| UIAutomator2 MCP | 随应用运行，提供设备信息、前台应用、截图、控件查找、点击、输入和滑动等工具 |
| 系统属性 | 搜索 `getprop` 结果，确认后用 `setprop` 写入并回读验证 |
| 设备日志 | 查看最近 800 条 Logcat 记录，按级别和关键词筛选，自动刷新并导出文本 |

## 快速开始

已有应用包时，解压后打开 `DroidDeck.app`。应用内含 ADB、scrcpy 和 UIAutomator2 设备端组件，无需安装 Python。要自行编译，请先看[从源码构建](#从源码构建)。

### 连接设备

- **USB**　开启手机的开发者选项和 USB 调试，使用可传输数据的数据线连接 Mac。解锁手机，在授权弹窗中允许调试。
- **无线调试**　让两台设备接入同一网络。按 `⌘ K` 打开「无线连接」，首次配对时填写手机配对弹窗中的地址和六位配对码。配对成功后，回到手机的「无线调试」主页，使用该页的 IP 和端口连接。**配对端口和连接端口可能不同。**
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

| 用途 | 工具 |
| --- | --- |
| 确认设备与界面 | `list_devices`、`device_info`、`current_app`、`screenshot` |
| 定位控件 | `dump_hierarchy`、`find_element` |
| 操作界面 | `click_element`、`click`、`swipe`、`press`、`set_text` |

建议先调用 `list_devices`，核对标记为 `selected` 的设备。其他工具可传入 `serial`，与界面所选设备不一致时会拒绝执行。控件可按 `resourceId`、`text`、`textContains`、`description` 或 `className` 查找。传入 `instance` 时从 0 开始计数。

**请仅在可信的 Mac 和网络环境中使用。** Mac 端只监听本机回环地址，校验 Host 和 Origin，无需密钥，本机进程可以读取屏幕并控制设备。首次使用需要 UIAutomator2 的工具时，DroidDeck 会尝试复用手机已有服务，或通过 ADB 在手机上临时运行内置的 `u2.jar`。该组件的 TCP 9008 端口可能被同一网络中的其他设备访问。每次请求结束后移除临时 ADB 转发。由 DroidDeck 启动的手机端代理会在空闲 15 秒、切换设备、暂停服务或退出应用时停止。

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

默认使用模拟 ADB，覆盖设备识别、属性读写、私有目录导出、批量传输、路径校验、取消清理、MCP 握手、工具调用和启停。UIAutomator2 测试使用开发工具附带的 `/usr/bin/python3` 模拟手机端 HTTP 服务。安装 FFmpeg 后还会运行截图、视频保存和投屏进程测试。

要验证真实设备，先将手机切到可以截图的测试页面，再运行以下命令。测试会读取前台应用与系统属性，尝试列出前台应用私有目录，截取一张图片并录制约 6 秒视频。临时文件随测试目录清理。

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
| [Resources](Resources) · [Scripts](Scripts) | 应用元数据、图标生成和编译脚本 |
| [Tests/DroidDeckTests](Tests/DroidDeckTests) | 模拟设备与真机测试 |
| [build](build) | 可公开的签名模板与 entitlements，真实配置仅保留在本机 |

## 第三方组件

DroidDeck 使用 [scrcpy](https://github.com/Genymobile/scrcpy)、Android Debug Bridge 和 [UIAutomator2](https://github.com/openatx/uiautomator2)。内置的 [Android 设备端组件](https://github.com/openatx/android-uiautomator-server-jar) 来源、版本及校验值见 [Resources/uiautomator2](Resources/uiautomator2/README.md)。打包时会检查组件完整性并复制许可文件，可在「偏好设置 → 开源许可」中查看。
