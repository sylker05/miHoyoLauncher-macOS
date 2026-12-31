// Compiled into PlayTools' macOS window component (AKInterface), not the launcher.
import AppKit

@MainActor
final class MHYMetalMenu: NSObject {
    private static let english = "Metal HUD"
    private static let title = "性能面板"
    private static let labels = [
        "Enable HUD": "启用性能面板", "Disable HUD": "停用性能面板",
        "Show HUD": "显示性能面板", "Hide HUD": "隐藏性能面板",
        "Enable Logging": "启用日志记录", "Disable Logging": "停用日志记录",
        "Position": "显示位置",
        "Top-Left": "左上角", "Top-Center": "顶部居中", "Top-Right": "右上角",
        "Center-Left": "左侧居中", "Centered": "正中间", "Center-Right": "右侧居中",
        "Bottom-Left": "左下角", "Bottom-Center": "底部居中", "Bottom-Right": "右下角",
        "Metric Presets": "性能指标预设", "FPS Only": "仅显示帧率", "Default": "默认",
        "Rich": "详细", "Full": "全部", "Reset Metrics": "重置性能指标",
        "Generate Performance Report": "生成性能报告",
        "5 Seconds": "5 秒", "30 Seconds": "30 秒", "1 Minute": "1 分钟",
        "5 Minutes": "5 分钟", "30 Minutes": "30 分钟",
        "Show Configuration Panel": "显示配置面板", "Hide Configuration Panel": "隐藏配置面板",
        "Copy HUD Configuration": "复制性能面板配置", "Set Main Layer": "设置主图层"
    ]

    private static let panelLabels = [
        "HUD": "显示", "Metrics": "指标", "Insights": "性能分析",
        "Enable": "启用性能面板", "Enable Encoder GPU Time Tracking": "跟踪编码器 GPU 耗时",
        "⚠️ May increase CPU cost of the HUD": "⚠️ 可能增加性能面板的 CPU 开销",
        "Enable Shader Compiler Logging": "记录着色器编译日志",
        "Enable Performance Insights": "启用性能分析", "Show Metrics Value Range": "显示指标范围",
        "Show Metrics with 0 Value": "显示值为 0 的指标", "Opacity": "不透明度", "Scale": "缩放",
        "User-defined": "自定义", "Export HUD Configuration": "导出性能面板配置",
        "Exported config can be passed in by using MTL_HUD_CONFIG_FILE": "可通过 MTL_HUD_CONFIG_FILE 加载导出的配置",
        "Custom": "自定义", "Reset Metric Values": "重置指标值", "Metal Device": "Metal 设备",
        "Layer Size and Composition": "图层尺寸与合成", "Layer Scale and Pixel Format": "图层缩放与像素格式",
        "Memory": "内存", "Screen Refresh Rate": "屏幕刷新率", "EDR Headroom": "扩展动态范围余量",
        "Thermal State": "温度状态", "Game Mode": "游戏模式", "FPS": "帧率", "FPS Graph": "帧率曲线",
        "Frame Number": "帧序号", "GPU Time": "GPU 耗时", "Present Delay": "呈现延迟",
        "Frame Interval": "帧间隔", "Frame Interval Graph": "帧间隔曲线", "Frame Interval Histogram": "帧间隔直方图",
        "Command Buffer and Encoder Count": "命令缓冲区与编码器数量", "Shader Compiler": "着色器编译器",
        "Disk Usage": "磁盘用量", "Command Buffer GPU Timeline": "命令缓冲区 GPU 时间线",
        "Encoder Time and GPU Timeline": "编码器耗时与 GPU 时间线",
        "⚠️ Requires Encoder GPU Time Tracking": "⚠️ 需开启编码器 GPU 耗时跟踪",
        "Top Labeled Command Buffers": "耗时最高的已标记命令缓冲区", "Top Labeled Encoders": "耗时最高的已标记编码器",
        "API Usage Patterns": "API 使用模式", "Frequent Render Target Change": "频繁切换渲染目标",
        "Optimize high-end games for Apple GPUs": "针对 Apple GPU 优化高端游戏",
        "Interleaved Blit Command Encoders": "交错使用的拷贝命令编码器",
        "Resource Synchronizaation": "资源同步", "Resource Synchronization": "资源同步",
        "Shader Compiler Activity": "着色器编译活动", "Understanding the Metal 4 core API": "了解 Metal 4 核心 API",
        "Creating Binary Archives": "创建二进制归档", "GPU Command Encoding - MTL4CommandBuffer": "GPU 命令编码：MTL4CommandBuffer",
        "Other Insights": "其他分析", "Game Mode Support": "游戏模式支持"
    ]

    private static let shared = MHYMetalMenu()
    private var translating = false

    private override init() {
        super.init()
        // The system adds the menu after the first frame and populates some submenus
        // only during tracking. Its NSMenu.title can be empty; use the parent item.
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification,
                     NSMenu.didBeginTrackingNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)), name: name, object: nil)
        }
        for name in [NSPopover.willShowNotification, NSPopover.didShowNotification, NSPopover.didCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(panelChanged(_:)), name: name, object: nil)
        }
    }

    private var panelObservation: NSKeyValueObservation?

    @objc private func panelChanged(_ note: Notification) {
        guard let popover = note.object as? NSPopover, let controller = popover.contentViewController,
              NSStringFromClass(type(of: controller)).hasPrefix("MTLHUDConfigViewController") else { return }
        panelObservation = nil
        guard note.name != NSPopover.didCloseNotification else { return }
        translatePanel(controller.view)
        // Each tab installs a new document in this scroll view. Observe just
        // that replacement, not every redraw or other windows in the game.
        let scroll = controller.view.subviews.compactMap { $0 as? NSScrollView }.first
        panelObservation = scroll?.observe(\.documentView) { [weak self] scroll, _ in
            DispatchQueue.main.async { [weak scroll] in
                if let page = scroll?.documentView { self?.translatePanel(page) }
            }
        }
    }

    private func translatePanel(_ view: NSView) {
        func localized(_ text: String) -> String? { Self.panelLabels[text] ?? Self.labels[text] }
        if let tip = view.toolTip, let text = localized(tip) { view.toolTip = text }
        if let popup = view as? NSPopUpButton {
            for item in popup.itemArray {
                if let text = localized(item.title) { item.title = text }
            }
        } else if let button = view as? NSButton, let text = localized(button.title) {
            button.title = text
        } else if let label = view as? NSTextField, !label.isEditable, let text = localized(label.stringValue) {
            // Preserve the original documentation links and warning styles.
            let value = NSMutableAttributedString(attributedString: label.attributedStringValue)
            value.replaceCharacters(in: NSRange(location: 0, length: value.length), with: text)
            label.attributedStringValue = value
        }
        for child in view.subviews { translatePanel(child) }
    }

    static func install() {
        shared.translate(from: nil)
    }

    @objc private func changed(_ note: Notification) {
        guard Thread.isMainThread else { return }
        translate(from: note.object as? NSMenu)
    }

    private func translate(from changed: NSMenu?) {
        guard !translating, let main = NSApp?.mainMenu else { return }
        var root = changed
        while let parent = root?.supermenu, parent !== main { root = parent }
        if let root, root !== main, root.supermenu !== main { return }
        // Do this synchronously: menuNeedsUpdate resets Show/Hide HUD immediately
        // before display. Setting a title posts another didChangeItem notification.
        translating = true
        defer { translating = false }
        for item in main.items where item.title == Self.english || item.title == Self.title {
            guard let hud = item.submenu, root == nil || root === main || root === hud else { continue }
            if item.title == Self.english { item.title = Self.title }
            if hud.title == Self.english { hud.title = Self.title }
            translateItems(in: hud)
        }
    }

    private func translateItems(in menu: NSMenu) {
        for item in menu.items {
            if let text = Self.labels[item.title] { item.title = text }
            if let tip = item.toolTip, let text = Self.labels[tip] { item.toolTip = text }
            if let child = item.submenu {
                if let text = Self.labels[child.title] { child.title = text }
                // Layer names are supplied by the app, not UI strings (even e.g. "Default").
                if item.title != Self.labels["Set Main Layer"] { translateItems(in: child) }
            }
        }
    }
}
