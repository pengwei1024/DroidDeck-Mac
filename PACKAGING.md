# DroidDeck 发布指南

[返回 README](README.md)

只想运行应用时，准备好 scrcpy 后执行 `./build.sh` 即可。以下步骤供需要用 Developer ID 发布 macOS 应用的维护者使用。

## 本机配置

在项目根目录执行以下命令。使用 `cp -n` 可以保留已有的本机配置。

```bash
cp -n build/signing.json.example build/signing.json
cp -n build/apple.env.example build/apple.env
chmod 600 build/apple.env
security find-identity -v -p codesigning
```

| 文件 | 如何填写 |
| --- | --- |
| `build/signing.json` | 把 `identity` 设为有效的 Developer ID Application 证书名称，保留末尾括号内的团队 ID |
| `build/apple.env` | 填写 `APPLE_TEAM_ID`。公证时使用 `APPLE_KEYCHAIN_PROFILE` 或 `APPLE_ID` |
| `build/entitlements.mac.plist` | 主应用权限清单，默认不申请额外权限 |

脚本按证书名称与团队 ID 匹配签名身份。证书对应的私钥需在本机钥匙串中可用。找不到匹配证书或存在多个同名身份时，脚本会停止。

**只在本机副本中填写真实值。** 两个 `.example` 文件会随源码公开。不要把账号、证书名称、Team ID、密码或密钥写进模板。

### 公证凭证

建议将凭证保存到 macOS 钥匙串。首次配置时运行以下命令，按提示填写 Apple ID、团队 ID 和 App 专用密码。

```bash
xcrun notarytool store-credentials "DroidDeck-Notary"
```

然后在本机的 `build/apple.env` 中设置 `export APPLE_KEYCHAIN_PROFILE="DroidDeck-Notary"`。如改用交互输入，请将配置名留空并填写 `APPLE_ID`，运行公证命令时按提示输入 App 专用密码。不要使用 Apple 账户的登录密码。

脚本兼容已有的 `APPLE_APP_SPECIFIC_PASSWORD` 配置。设置后，公证工具会通过命令行参数接收该值。共享电脑上建议使用钥匙串，避免密码出现在进程参数中。

## 构建与分发

| 命令 | 行为 |
| --- | --- |
| `./build.sh` | 本机临时签名，不加载本机 Apple 账号配置 |
| `./package.sh --check` | 检查签名身份、公证工具和必要配置，不上传、不验证公证密码 |
| `./package.sh` | 生成 Developer ID 签名的应用和 ZIP，不提交公证 |
| `./package.sh --notarize` | 将签名后的 ZIP 提交给 Apple，等待审核，成功后附加票据、重新压缩并复验 |

默认开启 Hardened Runtime。先签署 ADB 和 scrcpy，再签署主应用。脚本会验证应用签名，并解压生成的 ZIP 再次验证。配置中的 `gatekeeperAssess` 只控制是否额外执行 `spctl` 评估，不修改系统设置。

本地试用包位于 `dist/DroidDeck-local-arm64.zip`。正式签名和公证命令均写入 `dist/release/DroidDeck-macOS-arm64.zip`，请在发布前确认最新一次构建成功。分发应用时只选择正式 ZIP，避免打包整个工作目录。

## 推送源码前

初始化 Git 仓库后、提交前，在项目根目录执行以下检查。

```bash
git check-ignore -v --no-index build/apple.env build/signing.json
git ls-files -- build/apple.env build/signing.json
git status --short --untracked-files=all
git diff --cached --stat
```

第一条命令应显示两条忽略规则，第二条应无输出。如果文件已被 Git 跟踪，新增忽略规则不会取消跟踪。先运行 `git rm --cached --ignore-unmatch -- build/apple.env build/signing.json`，再复查暂存区。若真实凭证曾被推送到远端，请先撤销并更换相关凭证。

提交前还应检查新增的截图、日志、数据库和测试样本。README 只引用使用示例数据截取的界面图。检查浅色和深色两版后，按文件名将截图加入 `.gitignore` 的例外列表。原始设备截图和本地导出物应留在仓库之外。
