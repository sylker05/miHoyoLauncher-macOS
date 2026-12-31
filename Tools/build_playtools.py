"""Build the offline ARM64 Catalyst runtime. Run with python3 -I from the project root.

Input: PlayCover/PlayTools source tarball at REVISION. Output: a NEW directory to
package as Sources/mhyPlayCore/Resources/PlayTools. No dependency on PlayCover.app.
"""
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

REVISION = 'fbc88801b63c791e4ef597a2746676c69864ccc6'
URL = f'https://codeload.github.com/PlayCover/PlayTools/tar.gz/{REVISION}'
SHA256 = 'cba948f27377598d3633a325a45ebb995c35e1688a61840028ce3ceaef059d54'


def replace(file, old, new):
    text = file.read_text()
    if text.count(old) != 1:
        raise ValueError(f'Unexpected source layout: {file.name}')
    file.write_text(text.replace(old, new))


def configure_project(project, removed):
    # Drop the actual source groups, build phases and file references, including
    # the old mapping-only localization table. No scripts or remote packages.
    data = plistlib.loads(subprocess.check_output(['/usr/bin/plutil', '-convert', 'xml1', '-o', '-', str(project)]))
    objects = data['objects']
    discard = set()

    def discard_tree(ref):
        discard.add(ref)
        for child in objects[ref].get('children', []):
            discard_tree(child)

    for ref, obj in objects.items():
        if obj['isa'] in ('PBXShellScriptBuildPhase', 'XCRemoteSwiftPackageReference', 'XCSwiftPackageProductDependency') or \
                obj.get('path') in removed or obj.get('name') == 'Playtools.strings':
            discard_tree(ref)
    for ref, obj in objects.items():
        if obj.get('fileRef') in discard or obj.get('productRef') in discard:
            discard.add(ref)
    for ref in discard:
        del objects[ref]
    for obj in objects.values():
        for key in ('children', 'files', 'buildPhases', 'packageReferences', 'packageProductDependencies'):
            if key in obj:
                obj[key] = [ref for ref in obj[key] if ref not in discard]

    # Give each launcher source the same target membership as its host.
    for host, name in [('AKPlugin.swift', 'MetalMenu.swift'), ('PlayInput.swift', 'MouseInput.swift'),
                       ('PlayInput.swift', 'ApprovedPlugins.swift')]:
        host_ref, = [ref for ref, obj in objects.items() if obj.get('path') == host]
        build_ref, = [ref for ref, obj in objects.items() if obj.get('fileRef') == host_ref]
        group, = [obj for obj in objects.values() if host_ref in obj.get('children', [])]
        phase, = [obj for obj in objects.values() if build_ref in obj.get('files', [])]
        ids = hashlib.sha256(name.encode()).hexdigest().upper()
        file_id, build_id = ids[:24], ids[24:48]
        objects[file_id] = {**objects[host_ref], 'path': name}
        objects[build_id] = {**objects[build_ref], 'fileRef': file_id}
        group['children'].append(file_id)
        phase['files'].append(build_id)
    text = plistlib.dumps(data, sort_keys=False)
    if any(s in text for s in (b'shellScript', b'SwiftPackage', b'PBXBuildRule', b'SwordRPC')):
        raise ValueError('Unexpected build step')
    project.write_bytes(text)


def adapt(src):
    project = src / 'PlayTools.xcodeproj/project.pbxproj'
    tools = src / 'PlayTools'
    controls = tools / 'Controls'

    # Keep the game's display rotation command, not the editor menu or shortcuts.
    menu = (controls / 'MenuController.swift').read_text()
    rotation = (menu[menu.index('class RotateViewController'):menu.index('    @objc')] +
                menu[menu.index('    @objc\n    func rotateView'):menu.index('        DispatchQueue.main.asyncAfter')] +
                '    }\n}\n\n' + menu[menu.index('extension UIViewController'):menu.index('struct CommandsList')])
    cover = tools / 'PlayCover.swift'
    text = cover.read_text().replace('UserPluginLoader.initialize()', 'MHYApprovedPlugins.start()')
    text = text[:text.index('    @objc static public func initMenu')] + text[text.index('    static public func quitWhenClose'):]
    text = re.sub(r'^.*(?:menuController:|UserPluginLoader.initialize|DiscordIPC.shared.initialize).*\n', '', text, flags=re.M)
    cover.write_text('// Modified: standalone startup and display rotation only.\n' + text + '\n' + rotation)
    removed = ['Keymap', 'Editor', 'Controls/Frontend', 'Controls/Backend', 'Controls/ActionDispatcher.swift',
               'Controls/MenuController.swift', 'Utils/Toast.swift', 'Utils/UserPluginLoader.swift',
               'MysticRunes', 'DiscordActivity/DiscordIPC.swift']
    configure_project(project, {Path(name).name for name in removed})
    for name in removed:
        path = tools / name
        if path.is_dir():
            shutil.rmtree(path)
        else:
            path.unlink()
    for strings in tools.glob('*.lproj/Playtools.strings'):
        strings.unlink()

    # Native keyboard and controller events never pass through a mapping layer.
    play_input = controls / 'PlayInput.swift'
    text = play_input.read_text()
    text = text[:text.index('    static var touchQueue')] + text[text.index('    @objc func drainMainDispatchQueue'):]
    text = text[:text.index('        if !PlaySettings.shared.keymapping')] + '        MouseInput().install()\n    }\n\n' + text[text.index('    private func simulateGCMouseDisconnect'):]
    play_input.write_text('// Modified: direct mouse input only.\n' + text)
    prefs = tools / 'PlaySettings.swift'
    prefs.write_text(re.sub(r'^.*\b(?:keymapping|noKMOnInput)\b.*\n', '', prefs.read_text(), flags=re.M))
    protocol = src / 'Plugin.swift'
    text = protocol.read_text().replace('    var cmdPressed: Bool { get }\n', '')
    protocol.write_text('// Modified: no keyboard monitor.\n' + text[:text.index('    func setupKeyboard')] + text[text.index('    func setupMouseMoved'):])
    plugin = src / 'AKPlugin.swift'
    text = plugin.read_text().replace('    var cmdPressed: Bool = false\n', '')
    plugin.write_text(text[:text.index('    private var modifierFlag')] + text[text.index('    func setupMouseMoved'):])
    replace(plugin, '            var deltaX = event.scrollingDeltaX, deltaY = event.scrollingDeltaY', '''            guard let window = event.window, window === NSApp.keyWindow, window === NSApp.windows.first,
                  window.attachedSheet == nil, !(window is NSPanel) else { return event }
            var deltaX = event.scrollingDeltaX, deltaY = event.scrollingDeltaY''')
    # VideoSubscriberAccount is not available on Catalyst. Leave it untouched.
    window = tools / 'Controls/PTFakeTouch/NSObject+Swizzle.m'
    text = re.sub(r'- \(void\) hook_setCurrentSubscription:.*?\n\}', '', window.read_text(), flags=re.S)
    text = text[:text.index('bool menuWasCreated')] + text[text.index('@end', text.index('bool menuWasCreated')):]
    window.write_text('// Modified: window/input only.\n' + re.sub(r'^.*(?:_UIMenuBuilder|VSSubscriptionRegistrationCenter|VideoSubscriberAccount).*$', '', text, flags=re.M))
    replace(plugin, '        super.init()', '''        super.init()
        DispatchQueue.main.async { MHYMetalMenu.install() }''')
    # Both targets must use the same private root, even if the user's login name
    # differs from their home folder. No fallback to PlayCover's shared container.
    for file in (prefs, plugin):
        replace(file, r'URL(fileURLWithPath: "/Users/\(NSUserName())/Library/Containers/io.playcover.PlayCover")',
                'URL(fileURLWithPath: ProcessInfo.processInfo.environment["MHY_PLAYTOOLS_ROOT"] ?? NSHomeDirectory() + "/PlayTools")')
        file.write_text('// Modified for standalone launcher; see NOTICE.\n' + file.read_text())
    for extra in ('xcuserdata', 'project.xcworkspace'):
        shutil.rmtree(project.parent / extra, ignore_errors=True)


def prepare_input(tools):
    controller = Path(__file__).with_name('ControllerFocus.m')
    if controller.is_file():  # Published --local sources already include this target member.
        shutil.copyfile(controller, tools / 'Utils/ControllerFocus.m')
    controls = tools / 'Controls'
    for name in ('MouseInput.swift', 'ApprovedPlugins.swift'):
        source = Path(__file__).with_name(name)
        if source.is_file():  # The published archive already has both files in Controls.
            shutil.copyfile(source, controls / name)

    # +load runs before the approved plugin loader. Defer only the two mouse
    # overrides until we know whether this launch actually needs touch input.
    hooks = controls / 'PTFakeTouch/NSObject+Swizzle.m'
    header = tools / 'PlayTools.h'
    coordinator = controls / 'PlayInput.swift'
    if 'MHYInstallTouchMouseOverrides' not in hooks.read_text():
        pointer = '    [objc_getClass("IOSViewController") swizzleInstanceMethod:@selector(prefersPointerLocked) withMethod:@selector(hook_prefersPointerLocked)];'
        mouse = '''    if (([[PlaySettings shared] disableBuiltinMouse])) {
        [objc_getClass("GCMouse") swizzleClassMethod:@selector(current) withMethod:@selector(hook_GCMouse_current)];
        [objc_getClass("GCMouse") swizzleClassMethod:@selector(mice) withMethod:@selector(hook_GCMouse_mice)];
    }'''
        replace(hooks, pointer, '')
        replace(hooks, mouse, '')
        hooks.write_text(hooks.read_text() + '\nvoid MHYInstallTouchMouseOverrides(void) {\n' + pointer + '\n' + mouse + '\n}\n')
        header.write_text(header.read_text() + '\n__attribute__((visibility("hidden"))) void MHYInstallTouchMouseOverrides(void);\n')
        replace(coordinator, '        if PlaySettings.shared.disableBuiltinMouse {', '''        if MHYApprovedPlugins.desktopModeLoaded {
            DesktopPointer.shared.install()
            return
        }

        MHYInstallTouchMouseOverrides()
        if PlaySettings.shared.disableBuiltinMouse {''')


def prepare_runtime(src):
    prepare_input(src / 'PlayTools')
    # Also update an already adapted --local tree from the previous Source.tar.gz.
    # Inside a published archive the entry point is already in the Xcode target.
    loader = Path(__file__).with_name('PlayLoader.m')
    if not loader.is_file():
        loader = Path(__file__).parent / 'PlayTools/PlayLoader.m'
    shutil.copyfile(loader, src / 'PlayTools/PlayLoader.m')
    shutil.copyfile(Path(__file__).with_name('MetalMenu.swift'), src / 'MetalMenu.swift')
    # Keep the same code path for a fresh project and --local rebuilds of
    # an older archive that still requested a separate full-screen Space.
    plugin = src / 'AKPlugin.swift'
    text = plugin.read_text()
    menu = '        DispatchQueue.main.async { MHYMetalMenu.install() }\n'
    start = text.index(menu) + len(menu)
    end = text.index('        if let window = NSApplication.shared.windows.first {', start)
    text = text[:start] + '''        if Self.usesResizableContent {
            DispatchQueue.main.async { Self.observeContentLayout() }
        }
        if ProcessInfo.processInfo.environment["MHY_LAUNCH_WINDOW_MODE"] == "fullScreen" {
            DispatchQueue.main.async { Self.enterFullScreen(100) }
        }
''' + text[end:]
    marker = '    var screenCount: Int {'
    end = text.index(marker)
    start = end
    for prefix in ('    // A visible splash window', '    // Maximize just once', '    // Apply the launch mode once'):
        if prefix in text:
            start = text.index(prefix)
            break
    # The original getters use the complete frame and the first window in the
    # application. Replace them as a pair; --local archives already have both
    # getters in the generated block removed above.
    text = text[:start] + text[end:]
    original = '''    var mousePoint: CGPoint {
        NSApplication.shared.windows.first?.mouseLocationOutsideOfEventStream ?? CGPoint()
    }

    var windowFrame: CGRect {
        NSApplication.shared.windows.first?.frame ?? CGRect()
    }

'''
    text = text.replace(original, '')
    if 'var mousePoint:' in text or 'var windowFrame:' in text:
        raise ValueError('Unexpected AKPlugin window geometry getters')
    end = text.index(marker)
    plugin.write_text(text[:end] + '''    // Apply the launch mode once, after a stable key window replaces any splash.
    private static func enterFullScreen(_ remaining: Int, candidate: NSWindow? = nil, since: TimeInterval = 0) {
        guard remaining > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var next: NSWindow?
        if NSApp.isActive, let window = NSApp.mainWindow, window.isKeyWindow,
           window.isVisible, !window.isMiniaturized, !(window is NSPanel),
           window.attachedSheet == nil, window.sheetParent == nil,
           window.styleMask.contains(.resizable), window.screen != nil {
            guard !window.styleMask.contains(.fullScreen), !window.inLiveResize else { return }
            if window === candidate && now - since >= 2.5 {
                window.toggleFullScreen(nil)
                return
            }
            next = window
        }
        let start = next === candidate ? since : now
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak next] in
            enterFullScreen(remaining - 1, candidate: next, since: start)
        }
    }

    private static let usesResizableContent = ProcessInfo.processInfo.environment["MHY_RESIZABLE_CONTENT"] == "1"

    private static var resizableGameWindow: NSWindow? {
        guard usesResizableContent, Thread.isMainThread, let window = NSApp.mainWindow,
              !(window is NSPanel), window.sheetParent == nil,
              window.styleMask.contains([.titled, .resizable]), !window.styleMask.contains(.fullScreen)
        else { return nil }
        return window
    }

    // MouseInput expects a point relative to the bottom-left of the reported
    // rectangle. Do not mix a panel's mouse position with the main window size.
    var mousePoint: CGPoint {
        guard let window = Self.resizableGameWindow else {
            return NSApplication.shared.windows.first?.mouseLocationOutsideOfEventStream ?? .zero
        }
        let point = window.mouseLocationOutsideOfEventStream
        let layout = window.contentLayoutRect
        guard !layout.isEmpty else { return point }
        return CGPoint(x: point.x - layout.minX, y: point.y - layout.minY)
    }

    @objc var windowFrame: CGRect {
        guard let window = Self.resizableGameWindow else { return NSApplication.shared.windows.first?.frame ?? .zero }
        let layout = window.contentLayoutRect
        return layout.isEmpty ? window.frame : window.convertToScreen(layout)
    }

    private static weak var fittedWindow: NSWindow?
    private static var hostObserver: NSObjectProtocol?
    private static var remainingCorrections = 0

    private static func observeHost(_ window: NSWindow) {
        if let hostObserver { NotificationCenter.default.removeObserver(hostObserver) }
        fittedWindow = window
        guard let view = window.contentView else { return }
        // A late Catalyst layout can change only the view, without sending a
        // window resize. Recheck after it settles, not inside the frame setter.
        hostObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                              object: view, queue: .main) { [weak window] _ in
            guard let window, !window.inLiveResize, remainingCorrections > 0 else { return }
            DispatchQueue.main.async { [weak window] in
                if let window { alignHost(window) }
            }
        }
    }

    private static func alignHost(_ window: NSWindow) {
        guard window === fittedWindow, window === resizableGameWindow, !window.inLiveResize,
              !window.styleMask.contains(.fullSizeContentView), window.toolbar == nil,
              let view = window.contentView, let parent = view.superview else { return }
        // On restore, the scene and its Metal surface can already have their
        // new size while the AppKit host still includes the title bar.
        let layout = window.contentLayoutRect
        guard !layout.isEmpty, view.convert(view.bounds, to: nil) != layout, remainingCorrections > 0 else { return }
        remainingCorrections -= 1
        view.frame = parent.convert(layout, from: nil)
    }

    private static func fitGameContent() {
        guard let window = resizableGameWindow, !window.inLiveResize else { return }
        if window.styleMask.contains(.fullSizeContentView) {
            let layout = window.contentLayoutRect
            guard !layout.isEmpty, let view = window.contentView,
                  view.convert(view.bounds, to: nil).maxY > layout.maxY else { return }
            let frame = window.frame
            window.styleMask.remove(.fullSizeContentView)
            // Catalyst may round-trip the restored frame through scaled UIKit
            // points. Preserve the user's frame, never request a new zoom.
            if window.frame != frame { window.setFrame(frame, display: false) }
            observeHost(window)
        }
        // One correction for the old full-height host and one for the late
        // rounding pass. A view frame notification never renews this budget.
        remainingCorrections = 2
        alignHost(window)
    }

    private static func observeContentLayout() {
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didExitFullScreenNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let window = note.object as? NSWindow, !window.inLiveResize,
                      window.styleMask.contains(.fullSizeContentView) || window === fittedWindow else { return }
                // Do not change the style mask inside AppKit's layout callbacks.
                DispatchQueue.main.async { [weak window] in
                    if window === NSApp.mainWindow { Self.fitGameContent() }
                }
            }
        }
        fitGameContent()
    }

''' + text[end:])
    (src / 'NOTICE').write_text(f'''PlayTools & AKInterface — modified standalone edition (2026-12-31)
Upstream: https://github.com/PlayCover/PlayTools, revision {REVISION}, AGPL-3.0.
Changes: private settings, Simplified Chinese Metal HUD menus and configuration panel, direct mouse input
and native keyboard. Per-launch iOS model for uname.machine and read-only hw.machine
queries. No key mapping/editor, shared PlayCover container, Discord or keychain overrides.
Native controller enumeration at launch, on focus and on connection changes, with
per-launch aggregate counts. No controller remapping or interception of game callbacks.
Only explicitly enabled, content-verified plugins load. Plugin status reporting and
optional native full screen. With Unity Desktop Mode loaded, leave native pointer
preferences intact, refresh on focus/hover return and skip mouse-to-touch translation.
Resizable windows use the visible content area below the title bar for display and mouse input.
Source and build script: Source.tar.gz. Rebuild with Xcode using
python3 -I build_playtools.py --local . /path/to/new/output
''')
    shutil.copyfile(__file__, src / 'build_playtools.py')


def build(src, output, work):
    subprocess.run(['xcodebuild', '-project', str(src / 'PlayTools.xcodeproj'), '-scheme', 'PlayTools',
                    '-configuration', 'Release', '-destination', 'generic/platform=macOS,variant=Mac Catalyst',
                    '-derivedDataPath', str(work / 'DerivedData'), '-disableAutomaticPackageResolution',
                    f'SYMROOT={work}/Products', f'OBJROOT={work}/Objects', 'ARCHS=arm64', 'CODE_SIGNING_ALLOWED=NO', 'DEBUG_INFORMATION_FORMAT=dwarf',
                    'COMPILER_INDEX_STORE_ENABLE=NO', 'build'], check=True)
    product, = (work / 'Products').glob('Release*/PlayTools.framework')
    if (product / 'Versions/A').is_dir():
        product = product / 'Versions/A'
    framework = output / 'PlayTools.framework'
    framework.mkdir(parents=True)
    shutil.copy2(product / 'PlayTools', framework)
    shutil.copytree(product / 'PlugIns', framework / 'PlugIns')
    resources = product / 'Resources' if (product / 'Resources').is_dir() else product
    shutil.copy2(resources / 'Info.plist', framework)
    for locale in resources.glob('*.lproj'):
        shutil.copytree(locale, framework / locale.name)
    info = framework / 'Info.plist'
    fields = plistlib.loads(info.read_bytes())
    fields['MHYPrivateStorage'] = 1
    fields['MHYApprovedPlugins'] = True
    fields['MHYPluginReports'] = True
    window = (framework / 'PlugIns/AKInterface.bundle/Contents/MacOS/AKInterface').read_bytes()
    if b'MHY_LAUNCH_WINDOW_MODE' not in window or b'MHY_LAUNCH_FULLSCREEN' in window:
        raise ValueError('Unexpected window startup handling in AKInterface')
    if b'MHY_RESIZABLE_CONTENT' not in window or b'contentLayoutRect' not in window:
        raise ValueError('Missing title bar layout handling in AKInterface')
    fields['MHYLaunchWindowMode'] = True
    binary = (framework / 'PlayTools').read_bytes()
    if b'MHY_IOS_DEVICE_MODEL' not in binary or b'__interpose' not in binary:
        raise ValueError('Missing device model support in built PlayTools')
    fields['MHYDeviceModel'] = True
    if not all(symbol in binary for symbol in (b'MHY_CONTROLLER_SESSION', b'GCControllerDidConnectNotification',
                                               b'GCControllerDidDisconnectNotification', b'extendedGamepad')):
        raise ValueError('Missing native controller support in built PlayTools')
    fields['MHYNativeControllers'] = True
    info.write_bytes(plistlib.dumps(fields))
    for item in (framework / 'PlugIns/AKInterface.bundle', framework):
        subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--timestamp=none', str(item)], check=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep', str(framework)], check=True)
    for file in ('LICENSE', 'NOTICE'):
        shutil.copy2(src / file, output)
    with tarfile.open(output / 'Source.tar.gz', 'w:gz') as archive:
        def clean(info):
            if any(part in ('Build', 'xcuserdata', 'project.xcworkspace', '.git', '.github', '.DS_Store') for part in Path(info.name).parts):
                return None
            info.uid = info.gid = 0
            info.uname = info.gname = ''
            return info
        archive.add(src, arcname='PlayTools', filter=clean)


if __name__ == '__main__':
    source, dest = map(lambda s: Path(s).resolve(), sys.argv[-2:])
    if dest.exists():
        raise FileExistsError(dest)
    with tempfile.TemporaryDirectory() as scratch:
        work = Path(scratch)
        if sys.argv[1] == '--local':
            src = work / 'PlayTools'
            shutil.copytree(source, src, ignore=shutil.ignore_patterns('Build', '.git', 'xcuserdata'))
        else:
            if hashlib.sha256(source.read_bytes()).hexdigest() != SHA256:
                raise ValueError('Expected the pinned upstream archive from ' + URL)
            src = work / ('PlayTools-' + REVISION)
            with tarfile.open(source) as archive:
                if not all((m.isfile() or m.isdir()) and '..' not in m.name.split('/') and
                           m.name.split('/')[0] == src.name for m in archive):
                    raise ValueError('Invalid archive')
                archive.extractall(work)
            adapt(src)
        prepare_runtime(src)
        build(src, dest, work)
