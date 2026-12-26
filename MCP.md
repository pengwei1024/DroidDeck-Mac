# DroidDeck MCP 操作指南

打开 DroidDeck 后，将支持 Streamable HTTP 的客户端连接到 `http://127.0.0.1:17890/mcp`。改过端口时以应用设置为准。先调用 `list_devices`，其余工具都可附带 `serial` 指定当前选中的设备。切换设备后请重新确认。客户端缓存了旧工具时，重新连接并请求 `tools/list`。

下文每行 JSON 都是一组独立的 `tools/call` 参数。多个调用按顺序发送。文本结果中的 `false` 表示条件未满足或滚动未成功，`isError: true` 表示执行出错。输入操作丢失回执时先检查界面，直接重试可能重复操作。

## 启动应用并等待界面

将示例包名和 Activity 换成目标应用的实际值。可以先从 `current_app` 读取前台信息。只传 `package` 时，`app_start` 会先解析该包的启动器入口。没有启动器入口时请指定可从外部启动的 `activity`。相对 Activity 名以点开头。`app_wait` 默认等待 5 秒，最长 60 秒。`app_stop` 会强制停止应用，可能丢失未保存的数据。

```jsonl
{"name":"app_start","arguments":{"package":"org.example"}}
{"name":"app_wait","arguments":{"package":"org.example","activity":".MainActivity","timeoutMs":10000}}
{"name":"wait_until_gone","arguments":{"resourceId":"org.example:id/loading"}}
{"name":"wait_for_element","arguments":{"text":"相册","enabled":true}}
{"name":"click_if_exists","arguments":{"text":"稍后再说","timeoutMs":1000}}
{"name":"get_toast","arguments":{"clear":true}}
```

`element_exists` 只检查一次。`wait_for_element` 和 `wait_until_gone` 的默认超时为 5000 毫秒，`click_if_exists` 默认立即检查一次。三者均支持 0–15000 毫秒。Toast 来自手机端代理最近观察到的提示，未观察到时返回 `null`，传 `clear` 可在读取后清除记录。

## 查找多个控件和定位相邻控件

先用 `dump_hierarchy` 查看节点和属性，或用 `screenshot` 查看当前屏幕。`find_element` 返回首个匹配，`find_elements` 返回当前层级内全部匹配，`count_elements` 返回数量。

- 原生选择器支持 `text`、`description`，以及对应的 `Contains`、`StartsWith`、`Matches` 后缀。`packageName`、`resourceId`、`className` 也可附加 `Matches` 使用正则。
- 可组合布尔属性 `checkable`、`checked`、`clickable`、`longClickable`、`scrollable`、`enabled`、`focusable`、`focused`、`selected`。`index` 指同级位置，`instance` 指匹配序号，从 0 开始。
- 在起始控件上加 `child` 或 `sibling` 选择相对控件。两者任选其一，支持一层嵌套。查找父节点或更复杂的层级时，用独立的 `xpath` 条件，按原始 XML 的 `node` 标签和属性书写。
- XPath 可用于查找、计数、判断、等待、点击、双击、控件拖拽和弹窗规则。滚动容器、滚动目标、缩放、文本替换与追加使用原生条件。
- 内置 UIAutomator2 导出 XML 时会将部分表情和生僻字替换为 `..`，这也会影响 XPath。需要按原文匹配或核对输入时，请使用原生的 `text` 条件，或用 `find_element` 按 `resourceId` 读取控件文本。

```jsonl
{"name":"find_elements","arguments":{"packageName":"org.example","classNameMatches":".*Button","enabled":true}}
{"name":"count_elements","arguments":{"checkable":true,"checked":false}}
{"name":"click_element","arguments":{"resourceId":"org.example:id/toolbar","child":{"description":"返回"}}}
{"name":"long_click_element","arguments":{"text":"收藏","sibling":{"clickable":true},"durationMs":900}}
{"name":"find_element","arguments":{"xpath":"//node[@text='相册']/parent::node"}}
{"name":"double_click","arguments":{"xpath":"//node[@resource-id='org.example:id/photo']","intervalMs":80}}
```

## 列表滚动和手势

`scroll_to` 的目标条件写在顶层，`container` 默认选择首个可滚动控件。`scroll` 与 `fling` 支持 `forward`、`backward`、`beginning` 和 `end`。滚到首尾时可指定 `maxSwipes`，默认为 10，最多 30。水平列表传 `vertical:false`。

```jsonl
{"name":"scroll_to","arguments":{"text":"下载","container":{"resourceId":"org.example:id/list"}}}
{"name":"scroll","arguments":{"direction":"backward","vertical":false,"steps":55}}
{"name":"fling","arguments":{"direction":"end","maxSwipes":5}}
{"name":"drag_to","arguments":{"source":{"text":"一月"},"target":{"text":"三月"},"durationMs":600}}
{"name":"drag","arguments":{"unit":"percent","x1":10,"y1":40,"x2":85,"y2":40,"durationMs":400}}
```

读取 `device_info` 的 `displayWidth` 和 `displayHeight` 确认当前尺寸。坐标默认是整数像素，传 `unit:"percent"` 时可用 0–100 的小数，100 映射到对应轴的最后一个像素。同次调用的所有坐标共用一种单位。`click` 可加 `durationMs` 长按，`double_click` 的两次点击间隔为 40–500 毫秒。直线滑动用 `swipe`，多点与多指滑动见 [三指上滑示例](README.md#多指滑动和缩放)。

`pinch_in` 与 `pinch_out` 的 `percent` 表示双指在控件可见区域内移动的距离占可用行程的比例。相距最近时两指间隔 40 像素，传 100 时最远到达控件两侧。目标应用可能忽略很小的位移。`durationMs` 是目标时长，设备注入事件的开销会增加实际耗时。

分步触控适合按住、移动后停顿和再移动。以下四次调用应连续发送。按下时起算，`timeoutMs` 可设 250–10000 毫秒，默认 10000。移动不会重置时限。移动时长 `durationMs` 与停留时间 `holdMs` 各为 0–5000 毫秒。按住期间暂停后台监听，不允许插入其他设备操作，可截图。超时、设备切换、暂停服务或退出时会尝试向原设备发送抬起事件。

```jsonl
{"name":"touch_down","arguments":{"unit":"percent","x":20,"y":65,"holdMs":600}}
{"name":"touch_move","arguments":{"unit":"percent","x":50,"y":65,"durationMs":350,"holdMs":300}}
{"name":"touch_move","arguments":{"unit":"percent","x":80,"y":65,"durationMs":350}}
{"name":"touch_up","arguments":{}}
```

## 三指长按与局部截屏

在已把“三指长按”设为“局部截屏”的小米手机上，用一次 `select_screenshot_region` 调用即可拉出矩形。以下示例从屏幕宽度的 16.5%、高度的 31.6% 处拖到宽度的 60%、高度的 39.7% 处。手机会停在选框界面，供你调整、保存或取消。工具不会点击保存或分享。

```jsonl
{"name":"select_screenshot_region","arguments":{"unit":"percent","x1":16.5,"y1":31.6,"x2":60,"y2":39.7,"holdMs":1100,"durationMs":500}}
```

工具先核对系统设置，再同时按住三个点并全部抬起。等到系统的 `PartialScreenshot` 窗口获得焦点，才会单指划框。已有选框、窗口未出现或屏幕旋转时会停止。长按 `holdMs` 为 600–5000 毫秒，拖动 `durationMs` 为 100–2000 毫秒。返回的 `stroke` 是发送给系统的像素坐标。可用 `screenshot` 核对实际选框。

其他多指长按可用 `multi_long_press`。指定 2–10 个不同的点，同时按下，静止 100–5000 毫秒后全部抬起，默认 1000 毫秒。如果希望按住再让每根手指沿各自轨迹移动，用 `multi_swipe` 的 `holdMs`，最长 5000 毫秒。下列两行分别演示这两种操作。

```jsonl
{"name":"multi_long_press","arguments":{"unit":"percent","points":[{"x":31,"y":34},{"x":50,"y":33},{"x":69,"y":34}],"durationMs":1100}}
{"name":"multi_swipe","arguments":{"unit":"percent","paths":[[{"x":30,"y":50},{"x":30,"y":60}],[{"x":70,"y":50},{"x":70,"y":60}]],"holdMs":600,"durationMs":350}}
```

全静止的 `multi_swipe` 轨迹显式传入至少 100 毫秒的 `durationMs` 也会按长按处理。长按优先使用 Android 内置的 [uinput 测试命令](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/cmds/uinput/README.md) 临时注册触屏，结束后注销。设备缺少该命令或写入权限时使用 scrcpy，部分系统手势可能不识别这种输入。可在返回结果的 `backend` 字段查看本次所用通道。发送按下事件后若回执丢失，服务会尝试释放触点，不会再次执行手势。

## 文本输入、按键和系统操作

`set_text` 替换指定控件或当前焦点框的文本，空字符串可清空。`append_text` 读取原内容再追加，适用于可读的普通文本框。这两个工具直接请求控件写入，不会先点击控件。如需接着发送按键，可用 `focused:true` 确认焦点或先点击输入框。`insert_text` 使用手机剪贴板在光标处插入或替换选区，**会覆盖手机剪贴板**。`get_clipboard`、`set_clipboard`、`paste_clipboard` 分别读取、写入和粘贴手机剪贴板。设备限制读取时，插入会因无法确认写入而终止。

```jsonl
{"name":"set_text","arguments":{"resourceId":"org.example:id/search","value":"照片"}}
{"name":"append_text","arguments":{"value":" 2026"}}
{"name":"insert_text","arguments":{"value":"旅行"}}
{"name":"editor_action","arguments":{"action":"search"}}
{"name":"press","arguments":{"key":"volume_up","longPress":true}}
{"name":"press_keycode","arguments":{"keyCode":66}}
{"name":"key_combination","arguments":{"keyCodes":[113,29],"durationMs":100}}
```

- `editor_action` 支持 `go`、`search`、`send`、`next`、`done`、`previous`。设备须已选用 [UIAutomator2 AdbKeyboard](https://github.com/openatx/uiautomator2/blob/master/uiautomator2/_input.py)。DroidDeck 不会自动安装或切换输入法。普通回车可用 `press` 的 `enter`。
- `press` 支持 `power`、`camera`、`home`、`back` 等常用按键。`press_keycode` 可指定 `metaState` 或 `longPress`。`key_combination` 按修饰键在前的顺序传 2–8 个不同的 Android 键码，依赖设备的 `input keycombination` 命令。
- `open_notification` 打开通知栏，`open_quick_settings` 打开快捷设置。`screen_on` 亮屏但不会解锁，`screen_off` 息屏。`set_orientation` 的 `orientation` 可取 `natural`、`left` 或 `right`。`freeze_rotation` 传 `{"freeze":true}` 锁定当前方向，传 `false` 允许自动旋转。

## 自动处理弹窗与监听界面

`watch_popup` 在 `when` 匹配后点击 `target`，省略 `target` 时点击条件控件本身。建议同时指定包名与控件 ID，避免匹配其他页面的同名按钮。默认 30 秒内只点击一次。`maxTriggers` 取 1–10，多次触发需要条件消失后重新出现。只为确实希望自动处理的弹窗注册规则。

```jsonl
{"name":"watch_popup","arguments":{"when":{"packageName":"org.example","text":"发现新版本"},"target":{"packageName":"org.example","text":"稍后再说"},"timeoutMs":30000}}
{"name":"watch_ui","arguments":{"timeoutMs":60000}}
{"name":"list_watchers","arguments":{}}
{"name":"stop_watcher","arguments":{"id":"替换成注册时返回的 id"}}
```

`watch_ui` 对比 UI 层级，记录变化次数和最近时间。只想等一次变化时，用 `wait_for_change`，默认等待 5 秒。监测基于轮询，可能漏掉短暂变化和仅有像素变化的画面。监听时长为 1–300 秒，同一设备最多同时 4 个监听。可在 MCP 设置中停止全部监听。切换设备、暂停服务、退出应用时清空规则和记录。
