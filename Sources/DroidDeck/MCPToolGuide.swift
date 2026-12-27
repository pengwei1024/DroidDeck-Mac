extension MCPService {
    /// Localized help for the registered tools. Examples contain only tools/call arguments.
    struct ToolGuide {
        let title: String
        let summary: String
        let example: [String:Any]

        init(_ title: String, _ summary: String, _ example: [String:Any] = [:]) {
            self.title = title
            self.summary = summary
            self.example = example
        }
    }

    static let toolGuides: [String:ToolGuide] = [
        // 设备和屏幕
        "list_devices": .init("查看设备列表", "列出 ADB 设备、序列号和连接状态。selected 为 true 的设备是当前操作目标。"),
        "device_info": .init("读取设备信息", "查看屏幕宽高、旋转方向、亮屏状态和 Android API 级别，便于确定触控坐标。"),
        "current_app": .init("查看前台应用", "读取当前应用的包名和 Activity 名称，可用于启动应用或等待页面出现。"),
        "screenshot": .init("截取屏幕", "将当前屏幕截屏并返回 PNG 图片，可用来确认页面内容或手势效果。"),
        "dump_hierarchy": .init("读取界面层级", "以 XML 查看控件的文字、资源 ID、位置和层级关系。可隐藏不重要的节点。",
            ["compressed":false]),

        // ADB 调试
        "adb_shell": .init("执行 Android Shell 命令", "在所选设备上执行命令，支持管道和重定向。直接填写命令，省略 adb shell 前缀。返回标准输出、错误输出、退出码、超时及截断标记。命令可修改或删除设备数据。",
            ["command":"getprop ro.build.version.release","timeoutMs":10000]),

        // 控件定位与交互
        "find_element": .init("查找单个控件", "使用控件属性或 XPath 查找首个匹配项，读取文字、状态和可见范围。",
            ["resourceId":"org.example:id/search"]),
        "find_elements": .init("查找多个控件", "列出当前界面中所有匹配的控件。可组合多个属性筛选，也可单独使用 XPath。",
            ["packageName":"org.example","classNameMatches":".*Button","enabled":true]),
        "count_elements": .init("统计控件数量", "统计当前界面中符合条件的控件数量。没有匹配项时返回 0。",
            ["checkable":true,"checked":false]),
        "click_element": .init("点击控件", "点击目标控件可见区域的中心。可以用子控件或同级控件的属性定位。",
            ["resourceId":"org.example:id/toolbar","child":["description":"返回"]]),
        "long_click_element": .init("长按控件", "按住目标控件可见区域的中心再抬起，默认持续 800 毫秒。",
            ["resourceId":"org.example:id/photo","durationMs":900]),
        "element_exists": .init("检查控件是否存在", "立即检查一次。找到匹配控件时返回 true，否则返回 false。",
            ["text":"相册","enabled":true]),
        "wait_for_element": .init("等待控件出现", "等待匹配控件出现在界面中。默认等待 5 秒，超时返回 false。",
            ["text":"相册","enabled":true,"timeoutMs":5000]),
        "wait_until_gone": .init("等待控件消失", "等待匹配控件从界面消失。适合确认加载结束或弹窗关闭。",
            ["resourceId":"org.example:id/loading","timeoutMs":8000]),
        "click_if_exists": .init("存在时点击", "找到控件就点击一次，找不到则返回 false。默认立即检查，也可指定等待时间。",
            ["packageName":"org.example","text":"稍后再说","timeoutMs":1000]),
        "scroll_to": .init("滚动到控件", "在指定容器内滚动查找目标。省略容器时使用首个可滚动控件。",
            ["container":["resourceId":"org.example:id/list"],"text":"下载"]),
        "scroll": .init("滚动列表", "按指定方向滚动列表，也可滚到开头或末尾。水平列表请将 vertical 设为 false。",
            ["direction":"forward","steps":55]),
        "fling": .init("快速滚动", "快速滑动列表并让它惯性滚动。滚到开头或末尾时可限制滑动次数。",
            ["direction":"end","maxSwipes":5]),

        // 触控与手势
        "click": .init("点击坐标", "点击屏幕上的指定位置。默认使用像素，可改用百分比坐标或指定按住时长。",
            ["unit":"percent","x":50,"y":40]),
        "double_click": .init("双击目标", "按坐标或控件条件连续点击两次。两次点击的默认间隔为 80 毫秒。",
            ["xpath":"//node[@resource-id='org.example:id/photo']","intervalMs":80]),
        "swipe": .init("单指滑动", "从起点沿直线滑到终点，默认用时 300 毫秒。可用百分比坐标适配不同屏幕。",
            ["unit":"percent","x1":50,"y1":75,"x2":50,"y2":30,"durationMs":350]),
        "drag": .init("按坐标拖拽", "长按起点，再拖动到终点。durationMs 指定长按后的移动时长。",
            ["unit":"percent","x1":20,"y1":40,"x2":75,"y2":40,"durationMs":400]),
        "drag_to": .init("拖拽到控件", "长按起始控件并拖到目标控件。两端都可以使用控件属性或 XPath 定位。",
            ["source":["text":"一月"],"target":["text":"三月"],"durationMs":600]),
        "swipe_points": .init("沿轨迹滑动", "单指依次滑过 2 到 32 个坐标点，移动过程中保持接触。",
            ["unit":"percent","points":[["x":20,"y":60],["x":50,"y":35],["x":80,"y":60]],"durationMs":500]),
        "multi_swipe": .init("多指滑动", "支持双指、三指等 2 到 10 指手势。每根手指从不同起点同时滑动，可先按住再移动。MIUI 10 和 12.5 的三指下滑截屏可能拦截应用内三指手势。",
            ["unit":"percent","paths":[[["x":30,"y":50],["x":30,"y":65]],[["x":70,"y":50],["x":70,"y":65]]],
             "holdMs":600,"durationMs":350]),
        "multi_long_press": .init("多指长按", "同时按住 2 到 10 个不同位置，保持静止后一起抬起。默认长按 1 秒，示例为三指长按。MIUI 10 和 12.5 的三指下滑截屏可能拦截应用内三指手势。",
            ["unit":"percent","points":[["x":31,"y":34],["x":50,"y":33],["x":69,"y":34]],"durationMs":1100]),
        "select_screenshot_region": .init("局部截屏选框", "需在小米手机上开启三指长按局部截屏。触发后拖出矩形选框，不会保存或分享。",
            ["unit":"percent","x1":12.5,"y1":38,"x2":61,"y2":49.5,"holdMs":1100,"durationMs":500]),
        "pinch_in": .init("双指缩小", "在控件可见区域内合拢双指。省略控件条件时作用于根控件。",
            ["resourceId":"org.example:id/photo","percent":70]),
        "pinch_out": .init("双指放大", "在控件可见区域内分开双指。可用 percent 指定移动距离占可用行程的比例。",
            ["resourceId":"org.example:id/photo","percent":80]),
        "touch_down": .init("按住触点", "按住指定位置，随后可移动触点或截图。请用 touch_up 抬起，最长保持 10 秒。",
            ["unit":"percent","x":20,"y":65,"holdMs":600]),
        "touch_move": .init("移动触点", "先调用 touch_down，再移动到指定位置。可在终点停留，移动不会重置超时。",
            ["unit":"percent","x":70,"y":65,"durationMs":350,"holdMs":300]),
        "touch_up": .init("抬起触点", "结束分步触控。默认在最后停留的位置抬起，也可同时指定横纵坐标。"),

        // 应用与输入
        "app_start": .init("启动应用", "按包名启动应用。没有启动器入口时，可指定允许外部启动的 Activity。",
            ["package":"org.example"]),
        "app_stop": .init("强制停止应用", "强制停止当前 Android 用户的指定应用，可能丢失尚未保存的数据。",
            ["package":"org.example"]),
        "app_wait": .init("等待应用进入前台", "等待应用或指定 Activity 进入前台。超时返回 false。",
            ["package":"org.example","activity":".MainActivity","timeoutMs":10000]),
        "get_clipboard": .init("读取剪贴板", "读取手机剪贴板文本。内容为空、格式不支持或读取受限时可能返回 null。"),
        "set_clipboard": .init("写入剪贴板", "覆盖手机剪贴板中的内容并核对写入结果。传入空字符串可清空文本。",
            ["value":"旅行照片"]),
        "paste_clipboard": .init("粘贴剪贴板内容", "将手机剪贴板内容粘贴到当前焦点所在的输入框，可能覆盖选中的文字。"),
        "get_toast": .init("读取提示消息", "读取手机端代理最近观察到的 Toast 提示。可在读取后清除记录。",
            ["clear":false]),
        "set_text": .init("替换文本", "替换指定输入框中的内容，默认使用当前焦点框。传入空字符串可清空。",
            ["resourceId":"org.example:id/search","value":"照片"]),
        "append_text": .init("追加文本", "读取输入框原文后在末尾追加文字。仅适用于可读取的普通文本框。",
            ["resourceId":"org.example:id/search","value":" 2026"]),
        "insert_text": .init("插入文本", "在光标处插入文字或替换选区。此操作会覆盖手机剪贴板。",
            ["value":"旅行"]),
        "editor_action": .init("执行输入法动作", "触发搜索、下一项或完成等动作。手机需已选用 UIAutomator2 AdbKeyboard。",
            ["action":"search"]),

        // 系统与按键
        "open_notification": .init("打开通知栏", "展开手机通知面板，可接着查看通知控件或截取屏幕。"),
        "open_quick_settings": .init("打开快捷设置", "展开系统快捷设置面板或控制中心，不会切换面板上的开关。"),
        "screen_on": .init("点亮屏幕", "唤醒手机屏幕。设备处于锁定状态时仍需手动解锁。"),
        "screen_off": .init("关闭屏幕", "让手机息屏。根据设备的安全设置，再次亮屏时可能需要解锁。"),
        "set_orientation": .init("设置屏幕方向", "将屏幕转到自然方向、向左或向右旋转后锁定。可用 freeze_rotation 解除锁定。",
            ["orientation":"natural"]),
        "freeze_rotation": .init("控制自动旋转", "传入 true 锁定当前屏幕方向，传入 false 允许屏幕自动旋转。",
            ["freeze":true]),
        "press": .init("模拟按键", "按名称触发返回、主页、音量等 Android 按键，也可指定长按。",
            ["key":"back"]),
        "press_keycode": .init("发送按键码", "发送 Android 键码。可选长按或附加修饰键状态，两者不能同时使用。",
            ["keyCode":22]),
        "key_combination": .init("发送组合键", "同时按下 2 到 8 个不同的 Android 按键，修饰键排在前面。旧系统可省略时长，使用修饰键加一个普通按键。",
            ["keyCodes":[113,29]]),

        // 界面监听
        "watch_popup": .init("自动处理弹窗", "满足条件后自动点击目标控件，默认只触发一次。建议指定包名，避免误点其他应用。",
            ["when":["packageName":"org.example","text":"发现新版本"],
             "target":["packageName":"org.example","text":"稍后再说"],"timeoutMs":30000]),
        "watch_ui": .init("监听界面变化", "定期比较控件层级，记录变化次数和最近时间。仅画面像素改变时可能无法检测。",
            ["timeoutMs":60000]),
        "list_watchers": .init("查看监听列表", "查看当前设备正在运行和最近结束的监听，包括监听 ID、状态和触发次数。"),
        "stop_watcher": .init("停止指定监听", "使用注册时返回的监听 ID 停止单个规则。规则仍在运行且停止成功时返回 true。",
            ["id":"替换为监听 ID"]),
        "wait_for_change": .init("等待界面变化", "等待控件层级发生一次变化。默认等待 5 秒，超时返回 false。",
            ["timeoutMs":5000])
    ]
}
