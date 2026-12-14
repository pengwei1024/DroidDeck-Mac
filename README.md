# DroidDeck

在 Mac 上调试 Android 设备的原生 SwiftUI 应用。用键盘和鼠标操作手机，随时截图、录屏、复制前台 Activity，或直接进入调试应用的私有目录。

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
| 文件浏览 | 浏览共享存储和可调试应用的私有目录，按原格式导出文件，或将整个目录导出为 TAR |
| 系统属性 | 搜索 `getprop` 结果，确认后用 `setprop` 写入并回读验证 |
| 设备日志 | 查看最近 800 条 Logcat 记录，按级别和关键词筛选，自动刷新并导出文本 |

## 快速开始

已有应用包时，解压后打开 `DroidDeck.app`。应用内含 ADB 和 scrcpy，无需单独配置环境变量。要自行编译，请先看[从源码构建](#从源码构建)。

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

默认使用模拟 ADB，覆盖设备识别、Activity 解析、属性读写、文件导出、路径校验和命令超时。安装 FFmpeg 后还会运行截图、视频保存和投屏进程测试。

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

DroidDeck 使用 [scrcpy](https://github.com/Genymobile/scrcpy) 和 Android Debug Bridge。打包时会复制上游发行包中的许可文件，可在「偏好设置 → 开源许可」中查看。
