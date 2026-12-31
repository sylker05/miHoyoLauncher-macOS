// A disposable Mac app. Load the actual AKInterface bundle, never modify the
// test runner's main menu or rely on the launcher's own localization settings.
import AppKit
import MetalKit

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

func update(_ menu: NSMenu) {
    menu.delegate?.menuNeedsUpdate?(menu)
    menu.update()
}

final class Delegate: NSObject, NSApplicationDelegate, MTKViewDelegate {
    var window: NSWindow!
    var queue: MTLCommandQueue!
    var frames = 0
    var plugin: NSObject!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let url = Bundle.main.builtInPlugInsURL!.appendingPathComponent("AKInterface.bundle")
        guard let type = Bundle(url: url)?.principalClass as? NSObject.Type else { print("FAIL: AKInterface"); exit(1) }
        plugin = type.init()
        DispatchQueue.main.async { self.exerciseMenu() }
    }

    func exerciseMenu() {
        let main = NSApp.mainMenu!
        let other = main.items[1].submenu!.addItem(withTitle: "Default", action: nil, keyEquivalent: "")
        let item = main.addItem(withTitle: "Metal HUD", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "")
        item.submenu = menu
        let toggle = menu.addItem(withTitle: "Enable Logging", action: #selector(NSApplication.hide(_:)), keyEquivalent: "f")
        toggle.target = NSApp
        toggle.state = .on
        toggle.keyEquivalentModifierMask = [.shift, .command]
        check(toggle.title == "启用日志记录", "late menu attachment")
        toggle.title = "Disable Logging"
        check(toggle.title == "停用日志记录" && other.title == "Default", "dynamic titles and scope")
        check(toggle.action == #selector(NSApplication.hide(_:)) && toggle.target === NSApp && toggle.state == .on
              && toggle.keyEquivalent == "f" && toggle.keyEquivalentModifierMask == [.shift, .command], "menu behavior changed")
        let layers = menu.addItem(withTitle: "Set Main Layer", action: nil, keyEquivalent: "")
        layers.submenu = NSMenu()
        let name = layers.submenu!.addItem(withTitle: "Default", action: nil, keyEquivalent: "")
        check(name.title == "Default", "application layer renamed")
        main.removeItem(item)
        print("synthetic menu passed")

        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { exit(77) }
        self.queue = queue
        let view = MTKView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), device: device)
        view.delegate = self
        view.isPaused = true
        window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { timer in
            view.draw()
            if self.frames >= 4, let hud = main.item(withTitle: "性能面板")?.submenu {
                timer.invalidate()
                self.exerciseSystemMenu(hud)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            if self.frames == 0 { exit(77) }
            print("FAIL: no translated Metal menu after \(self.frames) frames")
            exit(1)
        }
    }

    func exerciseSystemMenu(_ hud: NSMenu) {
        let main = NSApp.mainMenu!
        check(!main.items.contains { ["Metal HUD", "Keymapping", "键盘映射"].contains($0.title) }, "old top-level menu")
        update(hud)
        let titles = Set(hud.items.filter { !$0.isSeparatorItem }.map(\.title))
        check(titles.contains("隐藏性能面板") && titles.contains("启用日志记录") && titles.contains("重置性能指标"), "HUD commands")
        check(titles.contains("复制性能面板配置") && titles.contains("显示配置面板") && titles.contains("设置主图层"), "HUD configuration")
        let submenus = ["显示位置": ["左上角", "顶部居中", "右上角", "左侧居中", "正中间", "右侧居中", "左下角", "底部居中", "右下角"],
                        "性能指标预设": ["仅显示帧率", "默认", "详细", "全部"],
                        "生成性能报告": ["5 秒", "30 秒", "1 分钟", "5 分钟", "30 分钟"]]
        for (title, options) in submenus {
            guard let menu = hud.item(withTitle: title)?.submenu else { print("FAIL: \(title)"); exit(1) }
            update(menu)
            check(Set(menu.items.filter { !$0.isSeparatorItem }.map(\.title)) == Set(options), title)
        }
        let index = hud.indexOfItem(withTitle: "隐藏性能面板")
        hud.performActionForItem(at: index)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            update(hud)
            check(hud.items[index].title == "显示性能面板", "hide HUD")
            hud.performActionForItem(at: index)
            update(hud)
            check(hud.items[index].title == "隐藏性能面板", "show HUD")
            self.exerciseConfiguration(hud)
        }
    }

    // Use the real Metal popover. Switching tabs discards the old controls.
    func exerciseConfiguration(_ hud: NSMenu) {
        let unrelated = NSButton(title: "Enable", target: nil, action: nil)
        window.contentView?.addSubview(unrelated)
        hud.performActionForItem(at: hud.indexOfItem(withTitle: "显示配置面板"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let root = NSApp.windows.first(where: { $0.isVisible && $0 !== self.window &&
                    $0.contentViewController.map { NSStringFromClass(type(of: $0)).hasPrefix("MTLHUDConfigViewController") } == true
            })?.contentView else { print("FAIL: no Metal configuration popover"); exit(1) }
            func controls(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { controls(in: $0) } }
            func checkPage(_ index: Int) {
                let views = controls(in: root)
                let buttons = views.compactMap { $0 as? NSButton }
                let fields = views.compactMap { $0 as? NSTextField }
                let titles = Set(buttons.map(\.title) + fields.map(\.stringValue))
                let expected = [["显示", "指标", "性能分析", "启用性能面板", "跟踪编码器 GPU 耗时", "不透明度", "显示位置", "导出性能面板配置"],
                                ["性能指标预设", "重置指标值", "游戏模式", "GPU 耗时", "帧率", "帧间隔曲线"],
                                ["启用性能分析", "API 使用模式", "资源同步", "游戏模式支持"], ["启用性能面板", "缩放"]]
                check(titles.isSuperset(of: expected[index]), "configuration page \(index): \(titles)")
                if index <= 1 {
                    let popup = views.compactMap { $0 as? NSPopUpButton }.first
                    check(popup?.itemTitles.first == (index == 0 ? "左上角" : "仅显示帧率") &&
                          popup?.itemTitles.last == "自定义", "configuration choices")
                    check(popup?.action != nil && popup?.target != nil, "missing configuration action")
                }
                if index == 2 {
                    let link = fields.first { $0.stringValue == "资源同步" }
                    check(link?.attributedStringValue.attribute(.link, at: 0, effectiveRange: nil) != nil, "documentation link")
                }
                if index == 3 {
                    check(unrelated.title == "Enable", "unrelated window translated")
                    print("Metal menu and configuration passed (\(self.frames) frames)")
                    exit(0)
                }
                let next = ["指标", "性能分析", "显示"][index]
                buttons.first { $0.title == next }?.performClick(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { checkPage(index + 1) }
            }
            checkPage(0)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
        frames += 1
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
let main = NSMenu()
for name in ["MetalMenuFixture", "View", "Window", "Help"] {
    let item = main.addItem(withTitle: name, action: nil, keyEquivalent: "")
    item.submenu = NSMenu(title: name)
}
app.mainMenu = main
app.run()
