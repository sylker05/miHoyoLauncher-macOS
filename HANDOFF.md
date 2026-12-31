# 2026-12-31 · 按点击查询游戏版本、下载丢包恢复及卸载清理（已改源码，测试和构建未执行）

## 目标与完成标准

最新要求：启动只读本地版本缓存和本地安装包，用户点击游戏（包括当前页）才在线查该游戏，切换取消旧查询，获取游戏优先，不能串行查全部。之前要求：下载途中误删 IPA 遇到 missing_package 时仅清理对应失效任务并重试；卸载游戏也清理对应 Preferences，不能影响别的游戏。需隔离测试通过、Release 编译通过；未获授权不执行真实下载、账号查询、清理或卸载。

## 已完成改动

非 Git 工作树，未提交。`Sources/mhy/mhyLauncher.swift` 启动仅 refreshPackages，select 递增 versionRequest 触发 .task(id:)；`Sources/mhy/mhyGameLibrary.swift` 的 refresh 不再循环所有游戏，仅按 preferences.game 查询，切换时取消并等待前次释放账号，获取弹窗抢占并仅在未启动下载时恢复。未查过版本不再判为未购买。`Tests/LauncherUITests/{LocalRenderTests,UpdateCheckTests}.swift` 更新旧的全量断言。README 已同步。

`Sources/mhy/mhyDownloads.swift` 处理提交、轮询失败、导出时的 missing_package，按游戏版本和任务 ID 复查，避免清理活动、歧义任务；只重试一次。临时 IPA 在保存期间丢失先重新导出一次。列表最多 1024 行，商店 ID 缺失时按已知包名和相同版本匹配，冲突拒绝；持续未看到记录约 60 秒报错，绝不因列表暂缺就删除或重提。`Sources/mhyCore/mhyService.swift` 识别流错误 JSON；`Sources/mhy/{mhyProgress,mhyDownloadPage}.swift` 状态提示与取消。测试 `DownloadCancellationTests.swift`、`LocalInstallTests.swift`。

`Sources/mhyPlayCore/mhyRuntime.swift` 将已有但未接入的 UninstallPreferences 用于卸载快照和确认后重检，随程序及数据移到废纸篓，成功后 rmdir 空目录；仅清除记录不动偏好。确认回调改成三个参数，`mhyGameLibrary.swift` 列出实际路径。`Sources/mhyStorage/mhyPaths.swift` 改为按需创建，兼容旧目录迁移。`GameFolderTests.swift`、`LocalInstallTests.swift` 和 UI_REFERENCE 已调整。

## 已验证结果

仅做了静态检查和源码修改。多次执行不同阶段隔离 swift test 均在启动前被 Auto Mode 审核阻断，同一命令原样再试一次仍返回 `The request to api-pirten-com/gpt-6.3-astra failed with HTTP 400`。这不是 Swift 测试失败，实际上本轮没有编译、没有运行任何测试、没有更新 Release，未触碰实际安装、用户偏好或账号。下面旧交接中的测试成功记录不适用于本次改动。

## 下一步精确行动

1. 先让用户在客户端把 Auto Mode 改为 default 或 acceptEdits；如仍有错误由网关管理员检查审核模型。核对关键文件及工作区状态，在可用的权限模式运行 `rg -n 'library\.refresh|startupCheck|refreshVersions|\.uninstall\(|所有游戏|版本缓存' Sources Tests UI_REFERENCE.md -g '*.swift' -g '*.md'`，查漏掉的批量断言及文档。核对 Swift 编译，做好快速切换、账号变化及获取弹窗打断的回归，建议将 startupCheck 改名为 selectionCheck。注意打开首页（没有点击）不应发起版本请求。
2. 每次都使用新隔离主目录：`ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) && CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" swift test --disable-automatic-resolution --filter 'testOnlySelectedGame|testVersionCache|testCachedNotPurchased|testAcquisitionPreempts|testVersionMarkers|testAutomaticFailures|UpdateCheckTests|DownloadCancellationTests|testDeletingLocalIPAWhileSaving|testUninstall|testGameFoldersSurviveDisconnectRepairAndUninstall|testDesktopPluginDeclineAndLegacyDisableAreRememberedPerGame'`。修复失败后重跑，确认非跳过。
3. 执行 `swift build -c release --disable-automatic-resolution --product miHoYoLauncher`，如实反馈，提醒用户重开新构建。不要把模拟测试当成真实下载已恢复。

## 踩坑与红线备忘

原代码确实会串行查所有游戏、使用 account.busy，但本身已有获取面板取消后台请求的机制；未证实这是「等待任务同步」的原因。该提示属于已提交后的列表匹配阶段，不能据此删缓存。不要删除整个 Preferences、Accounts、Downloads 或访问真实凭据和日志。不要越过权限审查。下面为历史无关任务，非当前优先级。

---

# 2026-12-31 · 游戏设置「手柄」独立分区已完成，原神内选项缺失仍待排查

## 目标与完成标准

游戏设置中在鼠标灵敏度下方常驻「手柄」，启动前提示「请先开始游戏才能查看手柄状态」，启动后展示本次游戏进程的实时手柄详情。

## 已完成改动

非 Git 工作树。`Sources/mhy/mhySettings.swift` 将原先「设备与窗口」下的单行诊断移到「鼠标」下方的独立「手柄」区；分开显示未启动、正在启动、无报告通道、等待报告、零设备和有设备状态，实时分行展示连接数、扩展配置数、首次检测、激活和连接／断开次数。更新 `Tests/LauncherUITests/NativeControllerTests.swift`、`UI_REFERENCE.md`。不改 PlayTools 或真实游戏，不恢复映射。

## 已验证结果

新建隔离主目录后 `swift test --disable-automatic-resolution --filter 'testControllerSettings|testGameSettingsStartsOutsideEditors|testNativeControllerOnConvertedIOS|testStartGameTracks|testDevicePickerStoresIDs'` → `Executed 5 tests, with 0 failures (0 unexpected)`。`swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (11.56秒)`，发布程序签名、PlayTools 资源一致性验证通过。未跑全量。

## 下一步精确行动

1. 重新打开 `.build/release/miHoYoLauncher`，查看「游戏设置 → 鼠标」下方的「手柄」。本次 UI 调整不需再更新已有诊断功能的 PlayTools。
2. 从新版启动器启动游戏后重新打开游戏设置，确认详情。
3. 若继续修原神内的手柄选项缺失，按下节已确认反馈操作，诊断位置以本节为准。

## 踩坑与红线备忘

这次只改启动器界面，没有修复游戏内选项缺失。不执行用户中断的真实安装和进程检查，不把系统枚举成功等同于游戏允许切换。

---

# 2026-12-31 · 原神实测：游戏进程「当前 1、扩展 1」，控制设备里没有「手柄」选项（未解决）

## 目标与完成标准

用户已在真实原神运行时看到启动器「原生手柄：当前 1、扩展 1」，但明确反馈游戏内没有「手柄」。不是已选手柄后按键无响应。最终要求原生手柄可选、可操作，支持冷启动和运行中连接，不恢复键盘映射。

## 已完成改动

非 Git 工作树。下节原生初始化、诊断和随包 Release 已交付，本次补记真实反馈，未再改实现或用户安装。后续若有其他会话修改，以磁盘最新文件为准。

## 已验证结果

用户的「当前 1、扩展 1」是游戏进程内部 GameController 的报告，不是启动器端的系统枚举。不能由此推断游戏引擎已经接纳设备、收到连接事件或允许切换模式。下节 20 项测试和 Release、签名已通过；真实游戏没有手柄选项，验收仍失败。用户中断了追加系统/安装检查命令，未执行，不要重试或视作已核验真实进程与插件版本。

## 下一步精确行动

1. 只需再确认原神进入世界后「设置 → 控制 → 控制设备」实际显示的是「键盘和鼠标」还是「触屏」，或该项根本不存在。无需重复询问是否有手柄，也不用再验证系统枚举。
2. 若是键鼠，优先排查桌面模式对游戏内设备选项的影响，先看本地资料及现有加载逻辑；若是触屏，优先查游戏初始化时机、手柄类型兼容与连接通知先后。以上均是假设，尚未证实是插件造成。此前只有自制桌面替身测试通过，不能替代真实插件。必要时征得用户同意再做有区分度的单次对照。
3. 确认具体根因后只修对应路径，使用独立前台宿主验证，并保留游戏内验收步骤。保持下节对隐私和原生输入的限制。

## 踩坑与红线备忘

不要再把「能枚举」当作「有手柄选项」，不要把禁用插件、重新配对或反复更新组件当作前提。不改真实游戏、签名、账号、存档、外部 PlayCover，不运行真实插件，不接管游戏按键回调，不伪造连接通知。下节中“待用户反馈”已由本节更新。

---

# 2026-12-31 · 原生手柄连接处理和本次启动诊断已交付，原神内验收待用户反馈

## 目标与完成标准

原神在 Xbox 已连接时冷启动、游戏运行中连接两种情形都要能选择手柄并正常操作。不要恢复键盘映射。真实游戏由用户更新组件后验证；系统枚举、测试宿主和虚拟按键均不能代替游戏内验收。

## 已完成改动

非 Git 工作树。对照本地固定版本上游 `Controls/Frontend/ControlMode.swift:80-89`，原版在连接时重新打开后台事件接收，还会占用扩展手柄回调给映射层。只保留前者。新增 `Tools/ControllerFocus.m` 在游戏 main 和插件前订阅连接、断开及应用激活，启动和事件发生时枚举全部扩展配置。`Tools/build_playtools.py` 和整套 `Sources/mhyPlayCore/Resources/PlayTools` 已同步，保留并行窗口白边和性能面板修复。`Sources/mhyPlayCore/{mhyControllerSession,mhyRuntime}.swift`、`Sources/mhy/{mhyGameLibrary,mhySettings}.swift` 通过每次启动独立的内存通道显示游戏进程内的原生手柄计数。退出后不保留，不记录设备身份或输入。已同步 `UI_REFERENCE.md`。新增 `Tests/Fixtures/NativeController.m`、`Tests/LauncherUITests/NativeControllerTests.swift`，与 `LocalInstallTests.swift` 共用编译工具；没有替换鼠标测试。

## 已验证结果

- 隔离还原旧行为：测试宿主主动清除后台事件接收后，系统虚拟手柄接入时旧版仍为关闭，修复版恢复开启。**未证实原神实际重置过该开关**，旧版常规前台测试也可识别 Xbox。未运行真实游戏或第三方插件。
- 用 iPhoneOS SDK 编译自制普通前台窗口，经启动器真实转换、安装及启动，桌面模式替身已加载／关闭各一次：`cold=1, Xbox=1, hot=2, end=1`。GCVirtualController 连接、虚拟按键传至宿主自己的回调、断开、诊断计数和跨启动隔离通过。不是物理 Xbox 热插拔实测。
- 从最新随包归档 `python3 -I Tools/build_playtools.py --local …` → `** BUILD SUCCEEDED **`。新隔离主目录定向 `swift test --disable-automatic-resolution --filter 'testNativeController|testBundled|testApprovedPlugin|testDesktopPlugin|testFullScreen_|testResizableWindow|testGameSettingsStarts|testDevicePicker|testDisplayAspectRatio|testEmbeddedPlayTools|testStartGameTracks|testPlayToolsPrivate|testInstallLocalIOS|testCatalyst|PlayToolsMenuTests'` → `Executed 20 tests, with 0 failures (0 unexpected)`，非全量。`swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (11.26秒)`；Release 启动器、框架签名通过，发布资源、测试资源与工程一致。未更改真实安装、存档或账号。

## 下一步精确行动

1. 用户退出游戏和旧启动器，运行 `.build/release/miHoYoLauncher`，在原神「游戏设置」确认「更新 PlayTools」，再启动游戏。不要代用户升级、重签或重装游戏。
2. 分别验证连接 Xbox 后冷启动、游戏已启动再连接；如仍失败，请用户在游戏运行时查看启动器「游戏设置 → 设备与窗口 → 原生手柄」一行，提供数字并说明是无手柄选项，还是能选但无响应。首次为 0 不代表当前为 0。
3. 若无诊断行先查版本和本次启动途径；当前与扩展均为 0 时查激活和连接通知，扩展非零时应转查游戏内输入模式和实际插件兼容性，别再把枚举等同于游戏支持。

## 踩坑与红线备忘

不接管手柄回调，不伪造系统通知，不主动配对、不修改游戏 plist 或外部 PlayCover，不恢复键盘映射和菜单。以下为历史记录。

---

# 2026-12-31 · 历史手柄排查：原神以前在 PlayCover 可识别 Xbox，现在启动器内不识别

## 目标与完成标准

最新反馈：用户确认以前在 PlayCover 运行同一游戏可以识别手柄，不要把禁用桌面插件或反复配对作为前提。需确认并修复原生手柄识别，保留已移除的键盘映射、编辑器和菜单的移除状态。验收：连接 Xbox 后冷启动以及游戏运行中连接均能在游戏内选择手柄；需用户实际验证，不能用枚举计数代替。

## 已完成改动

非 Git 工作树。上轮键鼠修复已交付 `Tools/{ApprovedPlugins.swift,MouseInput.swift,build_playtools.py}`、`Sources/mhyPlayCore/Resources/PlayTools`、`Tests/Fixtures/DesktopPointer.m`、`Tests/LauncherUITests/LocalInstallTests.swift` 与 `UI_REFERENCE.md`。仅目标桌面插件加载成功后跳过模拟触摸和鼠标禁用逻辑，重新获焦/鼠标进入时让系统重新评估原生指针偏好。上轮发布程序和签名已验证。并行窗口改动见下一节，须保留磁盘上的最新修改。手柄部分只做过只读比对和隔离探针，没改正式逻辑、真实游戏或配置。

## 已验证结果

- 本机原版 PlayCover.app 中的 `Contents/Frameworks/PlayTools.framework/PlayTools` 与项目组件直接比对：原版引用 `GCControllerDidConnectNotification`、`extendedGamepad`、`buttonA`，精简版三者均没有。两者都引用 `GCController`、`setShouldMonitorBackgroundEvents:`。这证明原版有额外的监听/按键处理，不证明它是原神原生识别的前提。默认 PlayCover 路径下没找到这款游戏旧偏好和映射，不能假定旧开关状态。相邻 `PlayCover-develop` 为外壳，`Cartfile.resolved` 指向 PlayTools v4.0.0-prerelease；`Tools/build_playtools.py` 删除了 Controls/Frontend、Backend、ActionDispatcher 和 Keymap，并改写 PlayInput 初始化。随包归档中 `Utils/ControllerFocus.m` 仅启用手柄后台事件，PlayInput 保留 displayLink，不负责连接通知。
- 蓝牙 Xbox 在线时，macOS 能识别 1 只，测试宿主启动最初常为 0、收到通知后为 1。旧隐藏探针 LSUIElement=true 即使前台也读到 0，去掉该标记后无 PlayTools 的 Catalyst 应用正常，是否声明 GCSupportedGameControllers 都能识别；实际原神没有 LSUIElement，不要改游戏 plist。直接 open 的早期测试桌面替身未加载，不计证据。
- 通过启动器真实安装/启动流程的**临时项目副本**中用普通前台 UIWindow、不模拟手势，已确认测试桌面替身加载成功和禁用时各 `controllers=1 xbox=1 extended=1 connects=1 disconnects=0`；定向测试 `Executed 1 test, with 0 failures`。测试时组件与已安装游戏及源资源逐字节一致。未执行真实游戏和第三方插件。早期隔离副本在系统临时目录触发组件校验失败，另一次复用鼠标手势模拟的探针崩溃未写结果，改为项目 `.build` 内单独副本和纯手柄宿主后成功。临时探针仅作参考，最后的独立测试源码在 `/private/tmp/mhy-pad.QREu8d/isolated-padonly/Tests`（若仍在）；不要复用移位后的构建缓存。原键鼠修复隔离定向 15 项通过、Release 和签名通过，非全量。

## 下一步精确行动

1. 先核对当前 `Tools/build_playtools.py` 和随包归档内容、并行窗口进度。定位与原版对应的 PlayTools 上游源码（不是 PlayCover 外壳），查 GCControllerDidConnectNotification 处理究竟只映射触摸，还是还负责原生初始化/控制器发现；避免直接把整个键盘映射模块恢复。区分游戏内无「手柄」选项与能选但按键无响应。
2. 首选加限定在本次启动、无按键内容和设备身份的原生手柄诊断，在真实运行时区分首次枚举、连接通知、重新获焦、扩展配置数量与断开。真实插件与隔离替身不同；不要伪造系统通知，不要占用游戏自己的手柄回调。若找到明确缺失逻辑，只修该部分。避免同时重建覆盖并行窗口组件。
3. 使用前台 Catalyst 宿主覆盖冷启动、热连接及桌面模式；隔离用户目录运行相关测试并签名验证。若有运行时变更，重建完整资源和 Release，用户确认更新后在游戏内验证。不要把临时手柄探针直接覆盖到正式鼠标测试。

## 踩坑与红线备忘

不能把移除手柄转触屏等同于系统不枚举，反之测试应用识别成功也不能排除游戏专用兼容问题。不要修改用户的 PlayCover、游戏安装、签名、存档或账号。不要恢复键盘监听或自动加载未授权插件。另一个窗口任务的原交接保留如下。

---

# 2026-12-31 · 星穹铁道插件管理、README 与 LICENSE（已完成）

## 目标与完成标准

用户指定「崩坏:星穹铁道」（插件管理中使用半角冒号），接入 https://github.com/buerstrd/HSR-PlayTools/releases/latest 。保留其他游戏的桌面插件和明确授权流程。

## 已完成改动

非 Git 工作树。`Sources/mhy/{mhyPlayCover,mhyDesktopPlugin,mhyPluginManager}.swift` 按国服星穹铁道标识选择发布源和 HSRPlayTools.dylib，管理页标题、推荐卡片游戏名、下载确认、文件查询、版本和首次启用提示随游戏切换。`Tests/LauncherUITests/{PluginManagerTests,LocalRenderTests}.swift` 和 `UI_REFERENCE.md` 同步。此前已按用户选择创建主项目 GPL-3.0-only 许可和 README，后者由用户继续编辑，不要覆盖。

## 已验证结果

通过公开发布元数据确认 1.0.7 附件名及 SHA-256 字段；未下载或执行第三方文件。新隔离主目录下插件管理、授权、启动及安装回归 `Executed 12 tests, with 0 failures (0 unexpected)`，实际窗口测试只使用自制夹具。`swift build -c release --disable-automatic-resolution --product miHoYoLauncher` 输出 `Build complete! (14.35秒)`，确认半角冒号文案和两款文件名均在发布版。

## 下一步精确行动

1. 用户重开 `.build/release/miHoYoLauncher`。2. 在「崩坏:星穹铁道 → 游戏设置 → 插件管理」确认推荐卡片及最新版本。3. 如用户信任来源，由用户选择下载并启用，重启游戏后看加载结果。

## 踩坑与红线备忘

未修改真实游戏、未代替用户启用第三方插件，未验证其在游戏内的功能。本次仅接入管理与授权，不改变随包运行时针对 Unity 插件的专用输入逻辑。上方并行会话的手柄排查独立保留。

---

# 2026-12-31 · 最大化冷启动白边与性能配置面板汉化（已完成发布版验证）

## 目标与完成标准

可调整窗口由系统恢复到最大化时，无需手动缩放即可贴合标题栏下方，保持外框、鼠标坐标和原生全屏行为。用户追加「顺便汉化一下性能面板里面显示配置面板哦」，包括实际弹出面板的各页而非只修改菜单。两项均已落地，尚未让用户在实际游戏内验收。

## 已完成改动

非 Git 工作树。`Tools/build_playtools.py` 中 AKPlugin 在移除覆盖样式时保留原外框，按 contentLayoutRect 和坐标转换校正宿主视图，监听该视图独立于窗口的迟到尺寸变更，限制每次窗口事件的校正次数，不强制最大化。`--local` 也更新 MetalMenu.swift。`Tools/MetalMenu.swift` 仅翻译 Metal 配置弹窗及其换页后重建的文档，涵盖「显示」「指标」「性能分析」、弹出选项、警告、帮助链接文字，保留链接目标、环境变量和原生操作。已更新 `Tests/Fixtures/MetalMenuApp.swift`、`Tests/LauncherUITests/LocalInstallTests.swift`、`UI_REFERENCE.md` 和 `Sources/mhyPlayCore/Resources/PlayTools` 的签名组件、NOTICE 及 Source.tar.gz。

## 已验证结果

- 原组件的隔离 Catalyst 样例观察到内容区 1512×858、宿主视图 1512×890，UIKit/Metal 已按 1964×1115 渲染；另有迟到的 1 点高宽误差。手动缩放后消失。初版两项回归测试在旧组件均失败，之后窗口夹具改为比较 AppKit 实际接受的初始外框。
- 使用原随包源码在新目录执行 `python3 -I Tools/build_playtools.py --local ...` → `** BUILD SUCCEEDED **`。新隔离目录设置 `CFFIXED_USER_HOME` 和 `MHY_RENDER_DIR` 后 `swift test --disable-automatic-resolution --filter ...`：`Executed 17 tests, with 0 failures (0 unexpected)`，包括宿主两次迟到布局、模拟退出全屏和上下边界鼠标位置、实际 Metal 配置弹窗及切页和链接、窗口模式、桌面输入、安装与启动。未跑全量。
- `swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (13.33秒)`。发布版资源与项目逐文件一致，`codesign --verify --strict --deep` 通过。发布组件的隔离 Catalyst 测试窗口连续 8 次启动，每次依次恢复可用区域、缩小、重新最大化，共 `observations: 24 mismatches: 0`。对比 NSWindow、宿主、场景、UIWindow、根视图和 CAMetalLayer，未打开用户游戏或实际切换全屏空间。

## 下一步精确行动

1. 提醒用户退出游戏和旧启动器，打开 `.build/release/miHoYoLauncher`，在游戏设置确认「更新 PlayTools」，未装时选择「添加 PlayTools」。不要代替用户操作。
2. 用户手动最大化后退出并连续重开，检查底部、顶部和鼠标命中；在「性能面板 → 显示配置面板」切换三页。若无问题，无需再改窗口和面板。
3. 并行会话在本轮打包后更新了 `Tools/ControllerFocus.m`、`Tools/build_playtools.py` 的 prepare_input、测试与手柄相关文档；这些新手柄改动不属于本轮发布验证，未回退。若后续需要重建，先核对最新资源，确保 AKPlugin 的 observeHost/alignHost 与 MetalMenu 的 panelObservation 仍在，保留并行工作，切勿用旧备份回盖。临时验证文件在 `/private/tmp/mhy-window.MTsvH5`，其中 previous 是本轮改动前的资源、final 是本轮发布资源，final-probe.* 里是无额外校正的自制 Catalyst 夹具。

## 踩坑与红线备忘

单独移除 fullSizeContentView 或仅监听 NSWindow.didResize 不足以处理迟到的宿主尺寸变化；不要固定减高或循环 resize。Metal 换页时 NSWindow.didUpdate 不可靠，实际为 NSScrollView.documentView 替换。保留 AppKit 原有动作与文档属性。不修改已安装游戏、真实配置、存档或系统设置。下方待修说明已由本节取代。

---

# 2026-12-31 · 历史反馈：最大化窗口冷启动后底部偶发白边

## 目标与完成标准

用户已确认顶栏遮挡修好。可调整窗口在最大化状态下重新打开时，有时底部留一条白边，手动重新调整最大化后暂时恢复，下次打开又出现。希望无需手动操作：画面顶端仍在标题栏下，底端贴合内容区，不裁切、无白边、鼠标与画面一致。这里是系统手动最大化或恢复的窗口，不是要求恢复已删除的「区域最大化」开关。

## 已完成改动

本次新反馈仅登记，尚未改代码。上一节的标题栏修复已生效。另一会话随后修改过 `Tools/build_playtools.py`、`Tests/LauncherUITests/LocalInstallTests.swift`，以磁盘最新内容为准，保留键鼠和焦点相关改动。

## 已验证结果

用户实测手动重新调整窗口可临时消除白边。下方 14 项旧测试未覆盖冷启动恢复最大化时的首帧和游戏实际渲染层，不代表本问题已解决。

## 下一步精确行动

1. 读取当前 `Tools/build_playtools.py`、窗口集成测试和 `Sources/mhyPlayCore/Resources/PlayTools/Source.tar.gz` 内的 AKPlugin、PlayScreen。核实当前组件与源码是否一致。先复现有标题栏、启动即恢复到屏幕可用区域的场景，不只测手动 resize 后的状态。
2. 在隔离的 AppKit/Catalyst 测试窗口中对比移除 fullSizeContentView 前后、下一轮布局和手动缩放后的 NSWindow.frame、contentLayoutRect、contentView、UIWindow、根视图和实际渲染层上下边界。区分窗口外框变化、内容区重复扣除标题栏与渲染层没刷新。只在实测有偏差时按实际可见区纠正，避免固定像素下移、重复减高度、循环 resize 或重新强制最大化。
3. 补冷启动复现测试，覆盖连续重开、手动最大化/还原、全屏退出和点击位置。修复后从最新归档隔离重建、验证签名、替换随包组件，运行定向测试和 Release 构建，提醒用户退出游戏再更新 PlayTools。

## 踩坑与红线备忘

不能把底部空白直接视为固定高度的偏移，盲目向下移整幅画面可能在顶部留下空隙或裁掉底部。保留正常窗口尺寸、自由比例、原生全屏及最新输入修复。不要擅自修改已安装游戏。

---

# 2026-12-31 · 可调整窗口顶部遮挡修复（已重建、发布版验证通过）

## 目标与完成标准

游戏在可调整窗口下，画面和鼠标使用标题栏下方的实际内容区，拉伸不累积扣减高度；固定窗口和原生全屏不受影响。默认自由比例，不自动最大化。随包组件、Release 和隔离测试已完成，尚未实测用户具体游戏。

## 已完成改动

非 Git 工作树。`Tools/build_playtools.py` 更新 AKPlugin：普通可调整游戏主窗口有标题栏覆盖时移除 fullSizeContentView，使用 contentLayoutRect 换算窗口和鼠标坐标，处理新主窗口、调整大小、退出全屏；仅显式全屏才触发原生全屏。已从随包本地源码重建并替换 `Sources/mhyPlayCore/Resources/PlayTools` 框架、NOTICE、Source.tar.gz，LICENSE 一致。`Sources/mhyPlayCore/{mhyRuntime,mhyDisplaySettings,mhyPlaySettings,mhyFullScreen}.swift`：仅分辨率 6 传 MHY_RESIZABLE_CONTENT；默认自由，旧 maximized 不再触发动作。`Sources/mhy/mhySettings.swift` 将设备与窗口置顶，移除正常机型说明与区域最大化，检查通过滚动到路径。机型预设 9 项与本地参考一致，保留启动器默认 M4（参考默认 M1），不是实际修改芯片和内存。已同步 `UI_REFERENCE.md` 和 `Tests/LauncherUITests/{DisplaySettingsTests,FullScreenTests,GameFolderTests,LocalInstallTests}.swift`。

## 已验证结果

- `python3 -I Tools/build_playtools.py --local <独立解包目录>/PlayTools <新输出目录>` → `** BUILD SUCCEEDED **`。相同 AppKit 标题栏覆盖样例，旧版 resizable 退出码 14（内容边界不符），新版 0，固定窗口均 0。新版验证三次调整尺寸。
- 隔离目录 `CFFIXED_USER_HOME` 与 `MHY_RENDER_DIR` 下 `swift test --disable-automatic-resolution --filter 'testFullScreen_|testResizableWindow|testGameSettingsStartsOutside|testDevicePicker|testDisplayAspectRatio|testBundled|testEmbeddedPlayTools|testStartGameTracks|testPlayToolsPrivate|testLocalInstall|testCatalyst'`：首轮 14 项 1 失败，路径测试 Tab 仍聚焦缩放 2.0。改为点击对勾下方的路径框，重跑 `Executed 14 tests, with 0 failures (0 unexpected)`。未跑全量。
- `swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (11.14秒)`；发布资源 AKInterface 与项目逐字节一致，包含新开关和 contentLayoutRect，`codesign --verify --deep --strict` 通过。

## 下一步精确行动

1. 用户退出游戏和旧版启动器，使用 `.build/release/miHoYoLauncher`，进入游戏设置点「更新 PlayTools」并确认（未安装时添加）。未改动用户实际游戏，不代替用户确认。
2. 冷启动后在普通窗口、拖动边缘、手动最大化、退出全屏时观察顶部和鼠标命中。旧配置显式比例优先，需要时手选「自由」。
3. 如仍遮挡，先确认游戏实际安装的组件为新版，再用自制 Catalyst 窗口比对 UIWindow.bounds、safeAreaInsets、NSWindow.contentLayoutRect；不要直接减固定高度。另一会话可能继续改切窗键鼠逻辑，已通知基于本次组件合并，后续变更请先检查最新工程与随包源码，避免覆盖。

## 踩坑与红线备忘

仅当前这节是本次窗口修复结论。下方历史中「区域最大化」和默认 16:9 需求已由用户取消；不要恢复。未对用户真实安装包或存档做任何改动。AppKit 模拟测试不等于真实游戏实测。已完成的组件验证不必重复，除非后续重建了资源。

---

# 2026-12-31 · 历史追加需求：全屏启动（游戏模式）与首次窗口就绪即生效

## 目标与完成标准

用户原话：「全屏启动加一个‘全屏启动（游戏模式）’的文本，然后 为什么区域最大化和全屏启动都有延迟？不能立马生效吗 毕竟是点击开始游戏启动的 就不能在启动这游戏获得了句柄，立马生效吗」。将开关文本改成 `全屏启动（游戏模式）`。取消两个模式额外固定等待，首个合适的游戏主窗口就绪时立即且只执行一次；不要声称能强制打开 macOS 系统游戏模式。

## 已完成改动

本追加需求尚未改代码。下方已完成所有游戏默认组合及双模式内置组件。非 Git 工作树。

## 已验证结果

下方 13 项定向测试、Release 及签名是有延迟的版本的验证结果，不代表新请求已完成。

## 下一步精确行动

1. `Sources/mhy/mhySettings.swift` 中更新开关标签和帮助文字，检查同排三项宽度。`Tools/build_playtools.py` 的 `prepare_runtime` 注入 AKPlugin 初始化与 `applyWindowMode`，目前每 0.2 秒轮询且有 1.0/2.5 秒稳定期，正是额外延迟的来源。改为主队列先尝试一次，监听窗口成为主窗口/关键窗口、应用激活、sheet 关闭等就绪事件，事件到来即尝试，必要时有界重试，成功立即清理监听。同步调整 `--local` 的旧模板替换逻辑使已打包源码可重复重建。
2. 修改 `Tests/LauncherUITests/LocalInstallTests.swift` 中 `testMaximize_bundledWindowAppliesExactlyOneSelectedMode`，原断言要求固定延迟，改为验证窗口就绪通知后立即执行、非活动/弹窗不执行、防重复；同步 `UI_REFERENCE.md`。在新建隔离目录解包当前 `Sources/mhyPlayCore/Resources/PlayTools/Source.tar.gz`，`python3 -I Tools/build_playtools.py --local <解包目录>/PlayTools <新输出目录>`，校验签名后整体更新随包资源。
3. 全新 `launcher-ui.XXXXXX` 目录配置 CFFIXED_USER_HOME 和 MHY_RENDER_DIR 后跑定向测试并重建 Release，核对内置框架签名，提醒用户更新该游戏的 PlayTools。

## 踩坑与红线备忘

启动器拿到的 NSRunningApplication 不是游戏的 NSWindow，窗口操作留在游戏内 AKInterface。保留对弹窗、非主窗口、已有全屏、手动缩放的保护，避免在窗口创建回调里同步重入全屏过渡。不要改游戏 Info.plist，不要修改用户安装包或重签用户游戏。

---

# 2026-12-31 · 所有游戏的默认窗口组合（已完成）

## 目标与完成标准

所有游戏无明确配置时：可调整窗口 + 自定义 16:9 + 区域最大化，原生全屏默认关闭。保留已有选择。

## 已完成改动

非 Git 工作树。`Sources/mhyPlayCore/mhyPlaySettings.swift` 默认启动模式改为 `.maximized`，保留新旧显式选择。`mhyDisplaySettings` 原有默认值已符合要求。更新 `Tests/LauncherUITests/{DisplaySettingsTests,FullScreenTests,LocalInstallTests}.swift` 与 `UI_REFERENCE.md`。

## 已验证结果

新隔离主目录定向 `swift test --disable-automatic-resolution --filter …`：`Executed 13 tests, with 0 failures (0 unexpected)`，包含未保存窗口模式的首次 Catalyst 启动、显示比例、旧配置和签名。`swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (10.65秒)`，发布资源一致且组件签名校验通过。未重跑全量测试。

## 下一步精确行动

1. 重开新版发布程序。2. 旧组件在游戏设置中由用户确认更新 PlayTools。3. 若需要验证默认值，使用未配置窗口模式的游戏；已显式关闭的游戏不会被覆盖。

## 踩坑与红线备忘

仅提供默认值，不批量改写用户已保存配置。窗口开关不改游戏 plist 或签名。以下双模式说明仍适用。

---

# 2026-12-31 · 区域最大化与全屏启动（取代下方双键方案）

## 目标与完成标准

用户最终选择同时保留「区域最大化」和「全屏启动」。游戏设置显示两个互斥开关，均关闭为普通窗口。仅写启动器偏好，不修改游戏 Info.plist、不重签、不申请辅助功能。旧版损坏签名的修改只允许使用单独的备份恢复入口。

## 已完成改动

非 Git 工作树。`Sources/mhy/mhySettings.swift`、`Sources/mhyPlayCore/{mhyPlaySettings,mhyRuntime,mhyGameOptions,mhyFullScreen}.swift`：按游戏保存单一 `launchWindowMode`，未设置时旧的开启选项沿用区域最大化。只有含 `MHYLaunchWindowMode` 的内置组件接收 `MHY_LAUNCH_WINDOW_MODE`。旧版恢复按钮仅在原文件备份、游戏身份和修改摘要对应时显示，用户确认才恢复并校验签名。与开关及启动分离。

`Tools/build_playtools.py` 和 `Sources/mhyPlayCore/Resources/PlayTools`：已更新签名框架、窗口组件、NOTICE 与配套源码。普通窗口不执行操作；区域最大化等待同一主窗口稳定 1 秒后按所在屏幕的 visibleFrame 调整一次；全屏启动等 2.5 秒再请求原生全屏。跳过启动弹窗、非活动窗口、已有全屏及手动调整中的窗口。不覆盖机型、插件和性能面板功能。同步 `UI_REFERENCE.md`、`Tests/LauncherUITests/{FullScreenTests,LocalInstallTests,MetalMenuTests}.swift`。

## 已验证结果

- Xcode `** BUILD SUCCEEDED **`；全新隔离主目录定向测试（testMaximize_、安装、启动、插件、机型、窗口菜单等）`Executed 13 tests, with 0 failures (0 unexpected)`。使用自制应用及实际随包窗口组件，拦截并检查三种模式的窗口动作次数；验证切换设置时游戏 plist、签名文件、可执行文件和组件原样不变，签名有效。未实际启动用户游戏或进入真实游戏全屏空间。
- `swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (16.12秒)`。Release 资源与项目资源一致，`codesign --verify --strict --deep` 通过。此次未重跑全量；此前首页布局和取消下载测试问题见下文。

## 下一步精确行动

1. 退出游戏和旧启动器，打开 `.build/release/miHoYoLauncher`。游戏设置如提示「更新 PlayTools」，需用户确认一次组件升级（不是模式切换）。不要直接替换用户游戏文件。
2. 先验证「区域最大化」保留菜单栏和 Dock，再单独测试「全屏启动」进入原生空间；两个开关都关时保持普通窗口。用户这台机器的原神在改动前只读检查签名已恢复正常，无旧版备份，不需额外修复。
3. 如有具体问题再针对实测反馈排查；不要把窗口测试通过当成真实游戏验证。之前收到过游戏全屏切换时崩溃的反馈，优先用区域最大化作为可用回退。

## 踩坑与红线备忘

不要恢复使用修改游戏 Info.plist 的办法：实测会破坏签名并可能导致 Launch Services -54。切换窗口模式不需要重新签名。不要修改用户已安装游戏、账号和存档。以下为历史记录，旧的双键方式已废弃。

---

# 2026-12-31 · 历史：全屏启动改为游戏 Info.plist 双键，已重建机型组件

## 目标与完成标准

按最新要求，保存「全屏启动」时直接将登记的游戏 `.app/Info.plist` 顶层 `UIRequiresFullScreen` 和 `UILaunchToFullScreenByDefaultOnMac` 设为布尔 true，不重新签名，不再用启动后的窗口切换。必须能撤销，区分成功写入与系统实际允许启动。

## 已完成改动

非 Git 工作树。`Sources/mhyPlayCore/mhyFullScreen.swift`、`mhyPlaySettings.swift`、`mhyGameOptions.swift`、`mhyRuntime.swift`、`Sources/mhy/mhySettings.swift`：以实际 plist 为准，保存时检查路径和原内容，保留 XML/二进制格式，在启动器偏好中留原始字节和修改后摘要，修改未被外部更改时切回可原样恢复；偏好写入失败回滚。告知不重签的影响。启动器不再传递旧的全屏启动参数或调用辅助功能。更新 `FullScreenTests.swift`、`LocalInstallTests.swift` 和 `UI_REFERENCE.md`。

机型组件已通过 `Tools/build_playtools.py --local` 从配套归档离线重建，完整替换 `Sources/mhyPlayCore/Resources/PlayTools`。自制 Catalyst 应用在 main 使用 uname 和两种 hw.machine 查询，验证 iPhone17,2（测试插件已启用）、iPad16,6（插件已停用）均正确。只读检查本机游戏中现有桌面插件：已授权、内容匹配、最近报告 loaded，不能据此认定插件的游戏内效果正常。没有改动用户实际安装的游戏。

## 已验证结果

- Xcode 组件 `** BUILD SUCCEEDED **`；`swift build -c release --disable-automatic-resolution --product miHoYoLauncher` → `Build complete! (10.53秒)`。Release 资源与源码目录一致，组件 `codesign --verify --strict --deep` 通过。
- 隔离 `swift test --disable-automatic-resolution --filter …` 全屏、机型、插件、启动及安装 11 项：`Executed 11 tests, with 0 failures (0 unexpected)`。
- 独立 Catalyst 探针：修改前正常运行；两个键写为 true 且不重签后，`codesign --verify` 返回 `invalid Info.plist (plist or signature have been modified)`，Launch Services 返回 `-54`，未执行 main；原样恢复后校验及启动恢复正常。未在真实游戏验证全屏或 120 帧。
- 全量测试未全绿：116 项中 40 项因隔离目录保护跳过，首页尺寸和图标两个用例共 13 条断言失败（实际 188×56，旧测试预期 252×64 等）。另用全新隔离目录单跑 `--filter LocalRenderTests` 40 项，39 通过，`testHostedCancelStopsDownloadFromPageAndMinimizedPanel` 4 条断言失败。未改无关的主页按钮及下载交互。

## 下一步精确行动

1. 使用新版 `.build/release/miHoYoLauncher`，若要启用机型功能，先退出游戏，在游戏设置中确认「更新 PlayTools」。这是组件升级而非全屏开关，会按既有流程重新本地签名游戏副本，勿未经用户同意操作。
2. 若尝试全屏开关后系统拒绝启动，切回原状态并保存恢复。若目标是可靠启动，和用户确认是否改为安装阶段原本的签名前写键，不要擅自引入保存时重签。
3. 如果要继续处理其他测试，先独立确认现行按钮 188×56 设计与旧测试的点击坐标，以及各测试组首次初始化隔离目录的顺序。

## 踩坑与红线备忘

不改真实游戏、账号或存档，不绕开签名验证。修改机型不代表游戏开放高刷；插件 loaded 只表示库已加载。下面为历史现场，旧的组件未重建、工具受阻、全屏方式等结论已被本节覆盖。

---

# 2026-12-31 · 历史：iOS 机型运行时修复初稿（已在上节完成重建）

## 目标与完成标准

按本机相邻的 `PlayCover-develop` 对照设置。13 英寸 iPad Pro M4 应为 `iPad16,6`，切换后由实际 Catalyst 应用读到该机器标识，而不只是设置页或 plist 显示正确。用户关心高刷新率；区分机型读取、游戏提供 120 帧选项和实际输出，不伪造帧率。

## 已完成改动

非 Git 工作树。对照 `PlayCover/Views/AppSettingsView.swift:223-234`、`PlayCover/Model/AppSettings.swift:66` 与启动器，映射正确。启动器已写私有 plist；精简版构建脚本删除了部分上游模块并将 PlayLoader 仅保留为启动入口，旧 NOTICE 明确没有 system-call overrides。尚未实测旧版返回值。

- 新 `Tools/PlayLoader.m` 与 `Tools/build_playtools.py`：在原生入口缓存启动器的本次机型，针对进程内 uname.machine 和只读 hw.machine 两种入口增加兼容处理；`--local` 重建时也替换入口，更新源码归档、NOTICE 和 `MHYDeviceModel` 能力标记。尚未编译验证 dyld 是否在此环境采用这些映射。
- `Sources/mhyPlayCore/{mhyPlaySettings,mhyRuntime,mhyPlayTools,mhyGameOptions}.swift`：校验机型编号、查询已安装组件能力，并传入 `MHY_IOS_DEVICE_MODEL`。`Sources/mhy/{mhySettings,mhyPlayToolsAction}.swift`：无支持时禁用并说明原因；支持时提示编号和当前屏幕的标称上限，不强设 120 Hz。
- `Tests/LauncherUITests/LocalInstallTests.swift` 的 `testBundledPlayToolsReportsDesktopPluginOnCatalystLaunch` 用独立测试应用实际在 main 读取三种查询，先 iPhone17,2，再禁用用户插件切回 iPad16,6。

## 已验证结果

只做了源码对照。Auto Mode 审核服务对 `api-pirten-com/gpt-6.3-astra` 返回 HTTP 400，正式构建和隔离测试各重试一次仍在执行前被拦截。无编译、签名、单测或游戏实测结果。`Sources/mhyPlayCore/Resources/PlayTools` 尚未更换，不能发布；只运行 swift build 会打包旧组件，机型控件会被禁用。

## 下一步精确行动

1. 请用户先切换权限至 `default` 或 `acceptEdits`。项目根执行 `work=$(mktemp -d /private/tmp/mhy-model.XXXXXX) && mkdir "$work/source" && tar -xzf Sources/mhyPlayCore/Resources/PlayTools/Source.tar.gz -C "$work/source" && python3 -I Tools/build_playtools.py --local "$work/source/PlayTools" "$work/output"`。查看生成目录、签名、NOTICE、源码和原资源，确认无其他并发修改，保留备份后整体替换 `Sources/mhyPlayCore/Resources/PlayTools`，不要只改 Info.plist。检查归档 PlaySettings 及与机型相关的现存实现。
2. 每次新建隔离主目录：`ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) && CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" swift test --disable-automatic-resolution --filter 'testBundledPlayToolsReportsDesktopPluginOnCatalystLaunch|testDevicePickerStoresIDs|testInstallLocalIOSAppWithEmbeddedFramework'`。修复编译、能力标记和实际查询结果，补无组件/旧版更新断言。不能把仅检查字符串或 plist 当实测。再全量隔离测试、`swift build -c release --disable-automatic-resolution` 和验证发布版资源；更新 `UI_REFERENCE.md`。
3. 真机验证须由用户确认更新已安装游戏的 PlayTools，再冷启动。检查系统显示配置和游戏帧率选项，必要时在自制应用中实测 UIScreen 与 CADisplayLink，不能保证改机型自动解锁高刷。

## 踩坑与红线备忘

不要动外部 PlayCover、真实账号/存档、用户已安装的游戏、系统刷新率、保护功能或未确认的组件。使用现有的本地自制测试应用，避免为验证而修改第三方应用。下文均为历史记录，本次改动尚未交付。

---

# 2026-12-31 · 安装完成后检测并迁移本机已有游戏数据

- 新增 `Sources/mhyPlayCore/mhyGameDataMigration.swift`：按当前游戏 bundle ID 在 `~/Library/Containers/<id>` 与 `~/Library/Application Support/<id>` 检测已有数据，优先选择 Containers；跳过空目录/仅元数据目录；复制时兼容容器 `Data/` 结构与扁平结构，只读源目录并写入启动器 `Containers/<id>/Data`，失败回滚已创建文件。
- `Sources/mhy/mhyGameLibrary.swift`：下载安装与本地 IPA 安装成功后，若是全新安装且检测到本机数据，弹出「检测到本机已存在游戏数据」的“是/否”窗口；选择“是”后后台复制并显示结果/失败提示，选择“否”不处理。
- 新增 `Tests/LauncherUITests/GameDataMigrationTests.swift`：覆盖 Containers 优先、Application Support 回退、空/仅元数据忽略，3 项通过。

---

# 2026-12-31 · 可执行产物改名 miHoYoLauncher 并显示中文应用名

- `Package.swift`：executable product 从 `mhy` 改名为 `miHoYoLauncher`（内部 target 仍为 `mhy`，资源 bundle 名不变）；`mhy` target 排除 `Info.plist` 避免资源警告。
- 新增 `Sources/mhy/Info.plist`，并通过 linker `__TEXT,__info_plist` 段嵌入可执行文件，`CFBundleDisplayName`/`CFBundleName` 均为「米哈游启动器 macOS 版」，`CFBundleGetInfoString` / `NSHumanReadableCopyright` 写入作者 Sylker；Dock/系统菜单显示中文应用名。
- 构建命令：`swift run miHoYoLauncher` 或 `swift build --product miHoYoLauncher`（Release 产物 `.build/release/miHoYoLauncher`）；旧的 `.build/release/mhy` 不再更新。

---

# 2026-12-31 · 修复 Apple 账号名长期显示旧昵称

## 目标与完成标准

启动器展示的 Apple 账号名要与 Apple 账户当前姓名一致，不能继续显示一年前缓存的旧昵称；已有登录会话和重新登录后都应能更新，失败不影响登录/下载。

## 根因

之前服务端取的是 App Store 账号摘要里的 `settings.nickname`，它是“发表 App 评论时使用的昵称”，与 Apple 账户姓名是两个字段，改名后不会跟着变；同时服务端 `ensureAccountName` 只在 `Auth.Name` 为空时拉取、`install()` 优先复用旧 `known.Name`，客户端 `session()` 也只在昵称为空时调用 `/api/profile`，旧值会被永久缓存。

## 已完成改动

- `Tools/appleseum-account-name.patch` / `Sources/mhyCore/Resources/service`：重新打补丁并编译内置服务。`grandslam.FetchUserInfo` 解析 `firstName`/`lastName`，新增 `Authenticator.FetchAccountName`；登录提交时（`install()`）优先通过 GrandSlam `fetchUserInfo` 取当前 Apple 账户姓名，失败才回退旧 App Store 昵称/已有名字；`/api/profile` 的 `refreshAccountName` 每账号每进程刷新一次，不再因为已有旧名字直接返回，并把变更写回会话 vault。
- `Sources/mhy/mhyAccount.swift`：`session()` 每次启动仍每个账号只调用一次 `service.profile()`，但不再要求本地昵称为空；服务端回传新名字后由 `remember` 写回 preferences 并刷新界面。
- `applekit/internal/grandslam/userinfo_test.go`：增加 `firstName`/`lastName` 解析断言。

## 已验证结果

- `go test ./internal/grandslam -run TestFetchUserInfo`、`go test ./backend/internal/session -run 'TestLogin|TestProfile'` 通过。
- 重建内置 `service`：`Appleseum v0.0.0 (794d907-x)`；`swift build -c release --disable-automatic-resolution`：Build complete!。
- 隔离主目录运行 `AccountNameTests`、`AccountLogoutTests`、`LoginGateTests` 共 6 项通过。

## 下一步精确行动

1. 重新运行 `.build/release/mhy`，在登录窗口重新登录 Apple 账号；登录后与下次启动时设置页/获取游戏弹窗会显示当前 Apple 账户姓名并覆盖旧缓存。

## 踩坑与红线备忘

`settings.nickname` 只是 App Store 评论昵称，不能当 Apple 账户名；不要恢复“仅 name 为空才刷新”或“优先 known.Name”的旧逻辑。旧会话若 heartbeat 凭据失效，主动重新登录即可刷新。

---

# 2026-12-31 · 无账号时强制弹出独立登录窗口

## 目标与完成标准

打开启动器时若没有可用账号，先显示一个与启动器同风格的独立登录窗口；在登录成功前不能关闭该窗口，也不能操作主窗口。登录成功后自动关闭登录窗口并显示主启动器。

## 已完成改动

- `Sources/mhy/mhyPreferencesView.swift`：新增 `mhyLoginGateView`（480×420，沿用设置页 `mhyTheme.panel` 深色面板、`mhySettingsStyle` 标题、`mhySettingsInput` 输入框与 `mhyActionStyle(primary:)` 金色登录按钮），支持账号/密码/双重认证验证码与错误提示，按回车提交；移除关闭按钮逻辑并屏蔽 Esc。
- `Sources/mhy/mhyLauncher.swift`：`mhyApp` 遵守 `NSWindowDelegate` 并订阅 `account.$preferences`；启动时若 `availableAccounts.isEmpty` 则只显示独立登录窗口、主窗口保持隐藏；登录成功后自动关闭登录窗口并显示主窗口。新增 `mhyLockedWindow` 子类重写 `performClose`/`close` 并在 `windowShouldClose` 中拒绝关闭，关闭按钮/最小化/缩放按钮隐藏且窗口不含 closable 样式，登录成功前 `Cmd+W`、关闭菜单、Esc 均无效；同时登录期间禁用主窗口鼠标事件。登录后重新退出（账号被标记 signedOut）也会再次锁出登录窗口。
- `Sources/mhy/mhyPreferencesView.swift`：设置窗口在账号列表变为空时自动关闭，避免退出登录后设置弹窗挡在登录窗口前。
- 新增 `Tests/LauncherUITests/LoginGateTests.swift`：隔离主目录下渲染 `mhyLoginGateView` 并检查 480×420 面板尺寸与深色背景。

## 已验证结果

- 隔离空主目录启动 `.build/out/Products/Release/mhy`：仅出现 480×420 登录窗口，1280×720 主窗口未显示。
- 隔离主目录预置已登出假账号启动：启动检查识别服务端未登录后自动切到 480×420 登录窗口（与旧残留配置自愈逻辑一致）。
- `LoginGateTests` 通过；`swift build -c release --disable-automatic-resolution`：Build complete!。

## 下一步精确行动

1. 用户运行 `.build/release/mhy`，确认无账号时先出独立登录窗口且无法关闭，登录成功后进入主界面。

## 踩坑与红线备忘

登录窗口关闭必须同时拦截 `performClose`、`close` 与 `windowShouldClose`，仅隐藏关闭按钮不足以阻止 `Cmd+W`。登录成功判断以账号列表恢复非空并完成 `selected` 为准。下面为历史记录。

---

# 2026-12-31 · 删除游玩时长记录，运行中按钮改为「运行中…」

## 目标与完成标准

不再统计、显示或持久化游戏游玩/累计时长；游戏运行期间主按钮只显示「运行中…」，退出后恢复「开始游戏」。已有持久化记录一并删除。

## 已完成改动

- 删除 `Sources/mhy/mhyPlayTime.swift` 与 `Tests/LauncherUITests/PlayTimeTests.swift`，并删除真实数据目录 `~/Library/Application Support/miHoYoLauncher/PlayTime/`（原有一份 `1467190251.plist`）。
- `Sources/mhy/mhyGameLibrary.swift`：`mhyGameState.playTime` 改为纯内存 `running` 布尔；`button` 运行态返回「运行中…」；启动成功置 `running=true`，收到退出通知后置 `false`；移除游玩时长保存、`saveActivePlayTimes()` 与启动器退出时保存逻辑；保留「启动后 1 秒内立即退出」提示（仅用会话内存开始时间判断，不落盘）。
- `Sources/mhy/mhyLauncher.swift`：移除「游戏详情」里的游玩时长区块及 `mhyPlayTimeDetails`，运行中按钮去掉每秒计时，仅显示暂停图标 +「运行中…」；移除退出时保存游玩时长。
- `Tests/LauncherUITests/LauncherUITests.swift`、`LocalInstallTests.swift`、`PlayToolsMenuTests.swift`：更新按钮文案/状态断言；启动测试额外断言退出后不会创建 `PlayTime` 目录，重新打开库也为未运行状态。
- `UI_REFERENCE.md`：同步移除游戏详情游玩时长说明，并将「游戏中」更新为「运行中…」无计时。
- 顺带补齐并发 WIP 中缺失的 `mhyGameOptions.beginPluginReport(id:names:)`（按 `Tools/ApprovedPlugins.swift` 约定写 `Plugin Status/<id>.plist` 的 `launchID` 与各插件 `pending` 状态），否则工程无法编译。

## 已验证结果

- `swift test --disable-automatic-resolution --filter 'testStartGameTracks'`（隔离主目录）：通过，验证启动后按钮为「运行中…」、退出恢复「开始游戏」、不生成 `PlayTime` 目录。
- `AccountLogoutTests`、`PlayToolsMenuTests` 等通过；`swift build -c release --disable-automatic-resolution`：Build complete!。
- 两个按钮尺寸/圆形切口语义测试仍受并发界面改动（按钮变成 188×56）影响失败，与游玩时长移除无关。

## 下一步精确行动

1. 用户直接运行 `.build/release/mhy`：游戏详情不再出现游玩时长；启动游戏后按钮显示「运行中…」，退出后恢复「开始游戏」。游玩时长配置已清空，不会重新生成。

## 踩坑与红线备忘

不要再引入任何游玩时长统计或持久化文件。保留运行中状态仅用于关闭游戏确认与禁用其他操作，不记录时间。下面为历史记录。

---

# 2026-12-31 · 退出登录清理账号与无主服务

## 目标与完成标准

点击「退出当前账号」后，账号不再作为已登录账号留在列表/被选中，也不会再出现「现有下载服务的账号与所选账号不一致，请关闭另一个启动器后重试。」；保留账号目录以便之后重新登录。

## 已完成改动

- 根因：旧版启动器异常退出后，服务进程被 launchd 托管成为无主进程（仍在监听 18080、持有账号目录 `.lock`），之后启动器以共享方式连接它；退出登录清掉其会话后 `terminate()` 不会结束共享进程。该已登出的服务仍被 `reuse()` 发现，`state.account == nil` 被当成「账号不一致」抛出误导错误；另外释放登录后 `selected` 残留指向已登出账号。
- `Sources/mhyCore/mhyService.swift`：`servicePort` 改为 `serviceEndpoint`，识别父进程为 launchd 或可执行文件已不存在的无主服务，先 SIGTERM（2 秒后 SIGKILL）清理再启动自有服务；复用同目录的已登出服务时不再抛「账号不一致」，只有已登录账号确实不同才报原错误；`terminate()` 先取消会话、对自有进程等待退出（2 秒后兜底 SIGKILL），避免退出/切换账号时连到正在关闭的旧进程。
- `Sources/mhy/mhyAccount.swift`：`mhyProfile` 增加可选 `signedOut`（旧配置兼容），退出登录会标记 `signedOut=true`、清空 `selected` 并保存；`availableAccounts` 只展示未登出账号，`selected` 也忽略已登出账号；`session()` 发现服务端确实已无账号时自动标记并清除选择（自愈旧的残留配置）；同邮箱重新登录时复用原账号目录并清除 `signedOut`。
- `Sources/mhy/mhyPreferencesView.swift`：账号下拉与登录表单判断改用 `availableAccounts` / `needsLogin`，退出登录后回到登录表单。

## 已验证结果

- 已结束真实环境中残留的旧版无主服务进程（旧构建路径已删除，SIGTERM 约 200ms 退出）。真实 `Settings.plist` 未手动改动，下次启动自动版本检查会自动把已登出账号标为隐藏并清除 `selected`。
- 新增 `Tests/LauncherUITests/AccountLogoutTests.swift`：旧配置解码与 `signedOut` 持久化、同目录复用已登出服务不报错、清理 launchd 托管的无主服务后启动自有服务；与 `AccountNameTests`、`AccountPackageCleanupTests` 共 7 项通过（隔离主目录）。
- `swift build -c release --disable-automatic-resolution`：Build complete!。全量测试有 2 个首页按钮布局用例（`LauncherUITests` 的按钮/圆形切口语义）失败，与本次账号/服务改动无关，来自并发进行的界面改动；其余 110 项通过（37 skipped）。

## 下一步精确行动

1. 让用户重新运行 `.build/release/mhy`，确认账号列表不再显示已退出账号（登录表单直接显示），重新登录同一 Apple 账号后可继续用原账号目录。
2. 若仍能复现代码报错，先只读检查 `lsof` 持有账号目录 `.lock` 的进程及其 `ppid`/可执行路径，确认是否又出现父进程不是启动器的旧服务。

## 踩坑与红线备忘

不要把 `state.account == nil` 当作「另一个账号的下载服务」；无主服务要先清理再启动；`terminate()` 必须等自有进程退出后再返回。保留账号目录，不要因退出登录删除目录或缓存。下面为历史记录。

---

# 2026-12-31 · 原神全屏过渡崩溃排查、按游戏授权加载插件

## 目标与完成标准

解决插件已导入但未执行；避免原神启动期间的原生全屏异常。插件按游戏和内容授权，启停不改游戏签名，不恢复任意插件自动执行、键盘映射或共享目录。实机效果待用户确认。

## 已完成改动

非 Git 工作树。`Tools/ApprovedPlugins.swift`、`Tools/build_playtools.py` 和 `Sources/mhyPlayCore/Resources/PlayTools/`（含源码、许可、签名运行时）接入显式授权插件。`Sources/mhyPlayCore/mhyRuntime.swift`、`mhyPlayTools.swift`、`mhyGameOptions.swift`、`mhyPlaySettings.swift` 及 `Sources/mhy/mhyDesktopPlugin.swift`、`mhyPluginManager.swift`、`mhySettings.swift`：按游戏选用启用的文件并检查签名、平台及内容；原神使用 fit 最大化，旧组件忽略 fit 而保持窗口模式。更新 `Tests/LauncherUITests/LocalInstallTests.swift`、`UI_REFERENCE.md`。先前已将顶栏和设置改名为「性能面板」，移除路径说明，保留校验，内置组件菜单已重建。

## 已验证结果

新隔离主目录设置 CFFIXED_USER_HOME 和 MHY_RENDER_DIR 后 `swift test --disable-automatic-resolution`：Executed 107 tests, with 0 failures (0 unexpected)。`swift build -c release --disable-automatic-resolution`：Build complete! (11.79秒)。Release 的组件及归档与源资源一致，codesign --verify --strict --deep 通过。隔离进程编译相同加载器，自制动态库验证未授权不执行、授权执行、替换后不执行。自制窗口验证 fit 不调用原生全屏。未运行真实游戏或用户插件，未修改真实安装或配置。

## 下一步精确行动

1. 告诉用户退出游戏，用新版启动器在「游戏设置」确认「更新 PlayTools」，再到「插件管理」启用已有桌面模式插件，重新启动游戏。无需重新下载或卸载。更新组件会对游戏副本重新本地签名，启停插件不改包。
2. 若用户仍报告无效，先只读确认游戏内置框架 Info.plist 有 MHYApprovedPlugins、游戏偏好中目标文件已启用，并核实是否有加载失败提示；不要输出个人目录、原始崩溃报告或完整环境。区分加载失败与插件本身兼容性。
3. 如需继续改进，可增加按游戏显示最近加载结果的 UI。实际游戏兼容性和窗口最大化效果须由用户验证，不把自制夹具当作真实游戏验证。

## 踩坑与红线备忘

三份原神异常栈均经 UIKitMacHelper 的 _windowDidEndFullscreenTransition 和 AppKit _didEnterFullScreen，当时游戏及插件签名通过，PlayTools 和 AKInterface 已载入，插件未在已载入镜像中。用户反馈重切全屏后能启动。原构建移除了 UserPluginLoader，导入只是保存；现在仅启用经确认的插件。不要使用环境注入、外部 PlayCover 配置、改游戏 Info.plist 实现全屏或删除用户数据。下面旧记录仅作历史参考。

---

# 2026-12-31 · Apple 账号昵称：服务端补拉并在客户端显示

## 目标与完成标准

登录/使用时拿到 Apple 账号昵称（App Store 账号摘要的 `settings.nickname`），设置页与获取游戏弹窗展示昵称，拿不到时回退手机号/邮箱。

## 已完成改动

- 内置 `Sources/mhyCore/Resources/service` 已替换为重新编译的 Appleseum：基于上游 `794d907` + `Tools/appleseum-account-name.patch`（原二进制备份在 `/tmp/service.original.bak`，未入库）。
  - 服务端 `wire.Account.name` 原本一直是空串；补丁在 `install()` 登录提交时向 App Store 账号摘要拉昵称写入会话 vault 的 `Auth.Name`，`/api/profile` 在旧会话 `Name` 为空时补拉一次（每账号每进程最多一次）并持久化，`/api/state` 的 `account.name` 随之有值。
  - 补丁文件：`Tools/appleseum-account-name.patch`。重建命令（需 Go 1.27 自动下载、Node）：`npm ci --prefix frontend` → `node scripts/backend_build.js --frontend-only` → `go build -trimpath -ldflags="$(node scripts/backend_build.js --ldflags)" -o Service ./backend/cmd/appleseum`。
- 启动器：
  - `Sources/mhy/mhyAccount.swift`：`mhyProfile` 增加可选 `name` 与 `displayName`（昵称优先，空则回退 email），旧 preferences plist 缺字段可正常解码；`session()` 在 `state.account.name` 为空时调用一次 `service.profile()` 触发服务端补拉并回读 state，随后把昵称写回 preferences；登录返回的 `user.name` 同样写入并持久化。
  - `Sources/mhy/mhyPreferencesView.swift`：账号下拉、tooltip、获取游戏弹窗的账号行改用 `displayName`（「重新登录」仍预填 email）。
  - 新增 `Tests/LauncherUITests/AccountNameTests.swift`。

## 已验证结果

- 在账号目录 APFS 克隆副本上实测新 `service`：`/api/profile` 首次 200 且耗时约 0.9s、之后 `state.account.name` 长度 10（非空，未记录具体内容），重启进程后仍保留；第二次 `/api/profile` 耗时 0.0016s；`/api/library` 正常返回 2 项。
- `swift build -c release --disable-automatic-resolution` 成功；隔离主目录测试 `AccountNameTests|AccountPackageCleanupTests|UpdateCheckTests`：`Executed 11 tests, with 0 failures`。

## 下一步精确行动

1. 重新运行新构建的 `.build/release/mhy`，选中现有账号：首次启动会自动补拉昵称，设置页与下载弹窗应显示昵称而不是手机号/邮箱。
2. 若苹果网络不可达会回退邮箱，下次启动会再试一次。

## 踩坑与红线备忘

昵称拉取是 best-effort，失败不能影响登录/下载/DRM；不要每次 `/api/profile` 都请求 Apple（已有 `nameChecked` 每账号一次保护）。下方为历史需求记录。

---

# 2026-12-31 · 装完就清：删除账号目录里的安装包缓存

## 目标与完成标准

下载安装成功后，服务在账号目录 `Accounts/<id>/packages/<sha256>.ipa` 保留的安装包缓存随安装完成一起清理，不再长期占用数 GB 空间。

## 已完成改动

- `Sources/mhyCore/mhyService.swift`：新增 `deleteLibraryItems(ids:csrf:)`，调用服务端现有 `POST /api/library/delete`。
- `Sources/mhy/mhyDownloads.swift`：新增 `libraryIDs(for:version:storeID:in:)`（只匹配已校验包的 bundle 与版本，缺 bundle 时回退 storeID）与 `discardLibrary(...)`（先取 state/csrf，再按 id 删除，失败返回 false，不抛错）。
- `Sources/mhy/mhyGameLibrary.swift`：`installDownloaded` 在安装成功并删除 dump 后调用 `discardLibrary`，并去掉安装成功后的 `Task.checkCancellation()`，避免取消竞态跳过清理；`submit` 在本地清理成功且当前已登录服务运行时同样调用。清理失败只提示「账号目录中的安装包缓存未能清理」，不算安装失败。
- `Sources/mhy/mhyAccount.swift`：新增 `activeService()`，仅在已运行且已登录所选账号时返回现有服务。
- 新增 `Tests/LauncherUITests/AccountPackageCleanupTests.swift`。

## 已验证结果

- 在账号目录的 APFS 克隆副本上启动内置 `service` 实测：`POST /api/library/delete` 带 `{"ids":[...]}` 与 `X-CSRF-Token` 返回 204，对应 `packages/<sha256>.ipa` 与 `packages` 行被删除，另一版本保留；真实账号未被改动。
- 新隔离主目录 `swift test --disable-automatic-resolution --filter 'AccountPackageCleanupTests|PackageCleanupTests|DownloadCancellationTests'`：`Executed 18 tests, with 0 failures (0 unexpected)`；`swift build -c release --disable-automatic-resolution`：`Build complete!`。

## 下一步精确行动

1. 已安装的旧缓存（原神 7.3.0、崩铁 4.8.0，合计约 5.6 GB）不会自动消失；重新安装同版本或另行调用删除接口才会清掉。
2. 重新运行 `.build/release/mhy`，对新下载安装的版本确认安装后 `Accounts/<id>/packages` 不再新增残留。

## 踩坑与红线备忘

删除范围只按已安装包的 bundle+版本匹配，不要改成清空整个 packages 目录或删除其他版本；`/api/library/delete` 失败时不能回报为安装失败。下方为历史需求记录。

---

# 2026-12-31 · 已完成：Metal 顶部菜单汉化、移除键盘映射、内置 PlayTools 自动安装

## 目标与完成标准

游戏的 Metal HUD 顶部菜单和动态子菜单使用简体中文，保留系统动作和快捷键。内置运行时不包含映射菜单、事件监听、编辑器或映射文件管理。符合条件的安装自动带上内置 PlayTools，已有受管安装经确认更新；不动外部 PlayCover 或用户已有的映射文件。

## 已完成改动

- 非 Git 工作树。`Tools/MetalMenu.swift` 直接编进 `AKInterface`；不再使用独立的 BuildMetalMenu 插件或用户插件加载器。按菜单所属关系识别真正的 HUD，处理空子菜单标题、首次渲染后插入、展开时重写显示／隐藏和动态报告时长。保留应用提供的图层名。
- `Tools/build_playtools.py`、`Tools/MouseInput.swift`：从固定版本的本地源码构建精简版，移除映射源码、旧菜单注册、按键切换、编辑器、配置字段、相关本地化和编译引用。保留原生键盘输入、鼠标、窗口和旋转。`Sources/mhyPlayCore/Resources/PlayTools` 已更新签名组件、LICENSE、NOTICE、Source.tar.gz；`Package.swift` 只复制内置资源。新增 `Tests/Fixtures/MetalMenuApp.swift` 和 `Tests/LauncherUITests/MetalMenuTests.swift`，已更新 `UI_REFERENCE.md`。
- 同目录另一会话负责 `mhyRuntime.swift`、`mhyPlayTools.swift`、`mhyPlaySettings.swift`、安装路径和设置界面等：本地签名的 Mac Catalyst 副本安装时自动处理内置版，受管旧版可从游戏设置更新；私有配置不要求映射字段，不再创建映射目录。全屏由偏好及启动参数控制，不再通过修改游戏 Info.plist 实现。当前入口以 `UI_REFERENCE.md` 为准。

## 已验证结果

- 本地固定版本源码构建及配套归档 `--local` 重建均为 `** BUILD SUCCEEDED **`。两套组件和 Debug/Release 资源均通过 `codesign --verify --strict --deep`，归档中的 MetalMenu、MouseInput、构建脚本与项目文件逐字节一致。配套项目及运行时源码中无映射模块、菜单注册和键盘监听实现。
- 新建隔离主目录后，定向 `swift test --disable-automatic-resolution --filter …` 13 项通过；完整 `swift test --disable-automatic-resolution`：`Executed 105 tests, with 0 failures (0 unexpected)`。含本地应用自动安装、重复处理、组件缺失、旧版更新、签名、全屏及私有路径测试。`swift build -c release --disable-automatic-resolution` 输出 `Build complete! (2.92秒)`。
- 自制应用通过 `Bundle.principalClass` 加载实际窗口组件，Metal 渲染后检查了菜单、9 个位置、4 个指标预设、5 个报告时长、反复显示／隐藏和其他菜单不受影响。发布版另测日志切换为「停用日志记录」再恢复「启用日志记录」。没有使用真实账号、游戏或存档；未在真实游戏核验鼠标手感和系统独立配置窗口。

## 下一步精确行动

1. 开发及隔离验证已完成。用户如要体验，重开 `.build/release/mhy`，退出游戏后在「游戏设置」按当前状态选择「更新 PlayTools」或「添加 PlayTools」，已是当前版本则不用重复操作。
2. 打开「Metal 性能面板」并保存，重新启动游戏后展开菜单。系统浮层、独立配置窗口、游戏自定义图层名不属于菜单汉化范围。
3. 如遇第三方自带组件或旧包签名失效，不强制覆盖；核实提示后用可信原始包覆盖安装，勿先卸载。后续修改 `Tools` 中的内置源码要重建整套资源；回归时用新建 `launcher-ui.XXXXXX` 目录设置 `CFFIXED_USER_HOME` 和 `MHY_RENDER_DIR`。

## 踩坑与红线备忘

系统 Metal 子菜单的 `NSMenu.title` 可能为空，且展开前才更新标题；不能只改初始文本。不要恢复任意插件的自动加载，不要替换来源不明的第三方框架，不要修改用户另装的 PlayCover 或删除旧键位数据。下方为历史需求记录，旧的「尚未实现」已被本节覆盖。

---

# 2026-12-31 · 历史需求：移除内置键盘映射、游戏安装时自动添加 PlayTools

## 目标与完成标准

用户追加要求：「最好把PlayCover内置的键盘映射相关的彻底删除，相关代码逻辑彻底删掉，包括.app 顶部栏的 键盘映射也不需要哦」。尚未实现。请与自动安装 PlayTools 一起处理，不能只隐藏按钮。先定位启动器及游戏 .app 顶部菜单的实际提供方，核对本项目内置的 PlayCover / PlayTools 源码、资源、设置读写、快捷键、事件处理与菜单注册。删除项目内专用于键盘映射的实现和入口，保留正常键盘输入、鼠标、窗口和其他 PlayTools 功能。若菜单来自外部预编译组件而本仓库无对应源码，明确说明缺少的源码及未完成范围，不能把只隐藏入口当作彻底删除。不要修改用户另装的 PlayCover 或删除用户已有的映射文件。更新相关文档及测试，使用隔离测试应用验证顶部菜单无此项、自动安装后也不会重新引入。

用户另一项要求：「然后游戏安装过程要求 自动安装PlayTools哦」。尚未实现。安装新游戏时自动处理 PlayTools，不需要用户再到插件管理点击添加。保留现有已带 PlayTools 的游戏，避免重复安装。完成后用隔离的自制测试应用验证，报告缺失组件及失败时的实际行为。

## 已完成改动

非 Git 工作树，同目录有并发编辑。`Sources/mhy/mhyDesktopPlugin.swift`、`mhyPluginManager.swift`：展示最新发布标签，校验下载并记录本地版本，插件页已删除「移除 PlayTools」「同步到游戏」和相关提示；只在已连接且未检测到组件时保留添加，限制 `expecting: .absent`。独立的游戏菜单未删。`mhySettings.swift`：游戏路径标题接收默认焦点，检查成功两条路径分别显示绿勾。`mhyGameLibrary.swift`、`Sources/mhyPlayCore/mhyRuntime.swift`：确认后应用及对应的容器子目录（含存档）一起移至废纸篓，断盘、链接、目录被替换及移除失败有保护。`mhyPlayTools.swift` 修正 SDK 标志名为 `SecCSFlags.noNetworkAccess.rawValue`。已改 `GameFolderTests.swift`、`PluginManagerTests.swift`、`LocalRenderTests.swift` 和 `UI_REFERENCE.md`。

## 已验证结果

新隔离目录 `ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) && CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" swift test --disable-automatic-resolution --filter 'testPlugin|testGameSettingsStarts|PlayToolsMenuTests|testUninstallTrashes|testGameFoldersSurvive'`：`Executed 11 tests, with 0 failures (0 unexpected)`。`swift build -c release --disable-automatic-resolution`：`Build complete! (11.51秒)`。未跑全量；使用模拟元数据和测试废纸篓，未访问真实账号、下载插件或卸载真实游戏。这些验证不包括最新自动安装要求。

## 下一步精确行动

1. 核对并发修改，查看 `Sources/mhyPlayCore/mhyRuntime.swift` 安装流程、`mhyPlayTools.swift` 的本地组件查找、状态判断与现有安装接口，以及 `Sources/mhy/mhyGameLibrary.swift` 安装入口，确认最新代码有无已接入的步骤。
2. 在共享安装流程接入自动添加，复用既有可信本地来源、状态检测及签名验证，不重复处理已内置的组件；明确无组件或处理失败时的提示，避免错误报告安装结果或留下过期安装记录。不要重新加回插件管理中的两个已删除按钮。
3. 在 `Tests/LauncherUITests/LocalInstallTests.swift` 等用隔离的测试程序覆盖新装、已有组件、缺失与失败路径，跑相关测试和 Release 构建，更新 UI 对照说明。

## 踩坑与红线备忘

不要覆盖并发改动、清空 .build、访问真实游戏或账号、联网抓取插件样例，勿绕过来源和签名校验。测试必须使用新的隔离主目录。以下为历史记录。

---

# 2026-12-31 · 四宫格底板提亮与游戏标题放大

## 目标与完成标准

只调浅左下角底板，主页左上角游戏标题等比放大 1.5 倍，侧栏白标不变。

## 已完成改动

非 Git 工作树。`Sources/mhy/mhyAppearance.swift` 新增 `hubPlate` 纯灰 `#303030`；`Sources/mhy/mhyLauncher.swift` 用于四宫格底板，主页标题框从 216×104 改为 324×156，保持左上对齐。已同步 `UI_REFERENCE.md`。

## 已验证结果

隔离目录运行 `swift test --disable-automatic-resolution --filter 'LocalRenderTests.testRender|testAllGameSelectionsHaveOfflineArtworkAndNews'`：`Executed 2 tests, with 0 failures (0 unexpected)`。`swift build -c release --disable-automatic-resolution`：`Build complete! (10.36秒)`。未重跑全量。

## 下一步精确行动

1. 两项界面调整已完成。2. 继续前核对当前文件及并行变更。3. 若要跟进旧全量失败，按下方记录隔离背景缓存后复测。

## 踩坑与红线备忘

底板使用独立颜色，不改共享 panel；不要放大侧栏白标和全部游戏页卡片。以下为历史记录。

---

# 2026-12-31 · 左下角四宫格再次缩小

## 目标与完成标准

进一步缩小四宫格并加大横纵间距，底板及点击范围保持不变。

## 已完成改动

非 Git 工作树。`Sources/mhy/mhyLauncher.swift` 的 `hubButton` 改为每格 8.5×8.5 点，圆角 1.75 点，横纵间距 3 点，整体居中 20×20 点，灰色底板仍为 48×48 点。`Tests/LauncherUITests/LocalRenderTests.swift` 补充边界和间隙检测，已同步修改 `UI_REFERENCE.md`。

## 已验证结果

新建隔离主目录后执行 `swift test --disable-automatic-resolution --filter 'LocalRenderTests.testRender|testHostedGridButtonOpensCardsAndSelectionReturnsToGame'`：`Executed 2 tests, with 0 failures (0 unexpected)`。`swift build -c release --disable-automatic-resolution`：`Build complete! (9.49秒)`。本轮未重跑全量。

## 下一步精确行动

1. 此次尺寸调整已完成，保留其他会话改动。2. 若续查上轮全量问题，先核对测试缓存隔离。3. 用新的临时主目录跑全量；上轮 `testRender` 本次定向重测已通过。

## 踩坑与红线备忘

尺寸是最终点数，不要再叠加旧的 0.8 缩放。不要改动游戏图标、灰色底板或可点击区域。以下为历史记录。

---

# 2026-12-31 · 游戏中按钮与立即关闭确认

## 目标与完成标准

「游戏中」左侧显示与开始游戏等大的黑圆，双竖线透出按钮底色，继续显示游玩计时。再次点击先确认，取消不关闭，确认后立即关闭本次启动的游戏，不影响其他实例；正常处理退出、计时和重新启动。

## 已完成改动

- 非 Git 工作树。同一目录有其他会话在改界面、媒体与测试，不要回退。`Sources/mhy/mhyLauncher.swift` 的 `mhyGameAction` 复用 24×24 单色镂空图标，运行时为 `pause.circle.fill`；启动器 `.alert(item: $library.closeRequest)` 显示游戏名、未保存提醒、立即关闭及取消。
- `Sources/mhy/mhyGameLibrary.swift`：`run` 不再切回游戏，生成绑定本次 NSRunningApplication 的 CloseRequest；`closeGame` 校验实例和状态后 `forceTerminate()`，只在收到退出通知时清理、停止计时及保存；手动秒关不报启动失败，失效的确认不影响重启的新实例。
- `Tests/LauncherUITests/LauncherUITests.swift`、`LocalInstallTests.swift` 增加图标像素和自制 AppKit 应用关闭测试。`UI_REFERENCE.md` 已同步。此前插件 API、行内进度、菜单和四宫格改动已交付。

## 已验证结果

- `swift build -c release --disable-automatic-resolution` 最后一次 `Build complete! (9.97秒)`。每轮都用新建隔离测试主目录。`swift test --disable-automatic-resolution --filter 'testCircularCutouts|testStartGameTracks|PlayTimeTests'`：`Executed 5 tests, with 0 failures (0 unexpected)`，包括重启旧确认无效、实际关闭测试进程、取消和计时。未操作真实游戏，未手点实窗确认框。
- 较早全量 86 项跳过 2 项、0 失败。并发改动后最后 `swift test --disable-automatic-resolution`：`Executed 89 tests, with 3 failures (0 unexpected)`，本次图标和关闭用例仍通过。`LocalRenderTests.swift:560` 的 `testRender` 报 `XCTAssertGreaterThan failed`；`MotionBackgroundTests.swift:77,84` 的 `testOfflineSelectionIgnoresLooseFilesAndUsesOnlyCachedCatalog` 两处 `XCTAssertNil failed`，该用例单独在全新目录运行通过。

## 下一步精确行动

1. 保留并发修改，先核对 `LocalRenderTests.swift:560` 当前断言与对应界面，确认哪些离屏测试在同一个临时主目录产生了背景缓存。不要直接修改断言绕过失败。
2. 在新隔离主目录对比单跑与全量，检查测试之间的缓存隔离和是否意外加载在线媒体；未确认前不要改动其他会话的背景逻辑。命令：`ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) && CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" swift test --disable-automatic-resolution`。
3. 如需实窗验收，使用可丢弃的自制测试应用，确认「游戏中」弹窗、取消、立即关闭及恢复「开始游戏」。本次功能已落地，不要重复实现。

## 踩坑与红线备忘

不能按名称或包名批量结束进程，不能把发出关闭请求当作已经退出。只用临时测试应用；不接触真实账号和游戏包，不清空 .build。用户已提供插件发布 JSON，勿主动查询 GitHub。以下是历史记录。

---

# 2026-12-30 · 游戏路径、离线修复、卸载和菜单精简

## 目标与完成标准

移除启动兼容性、游戏菜单的重复入口与分隔线、获取弹窗的手选 IPA 按钮。已安装游戏可独立配置 Applications、Containers，离线保留开始游戏，能修复路径并确认卸载。以隔离目录测试和发布构建验收。

## 已完成改动

- 非 Git 工作树。`Sources/mhyPlayCore/mhyInstallation.swift` 新增兼容旧版的安装记录、按游戏校验/迁移/恢复路径；`mhyRuntime.swift`、`mhyAppInfo.swift`、`mhyMachO.swift`、`Sources/mhyStorage/mhyPaths.swift` 接入显式路径范围、启动、更新及卸载。下载及配置仍限定在启动器原目录。
- `Sources/mhy/mhyGameLibrary.swift`、`mhyGameHub.swift`、`mhyLauncher.swift` 区分有安装记录与可启动，断盘后引导设置；菜单提供确认卸载。`mhySettings.swift` 增加两个可编辑父目录和独立红色错误提示。`mhyPreferencesView.swift` 移除工作目录设置和手选文件入口。保留自动本地扫描、版本号详情和侧栏四宫格。已更新 `UI_REFERENCE.md` 和 `Tests/LauncherUITests/GameFolderTests.swift`。
- 同目录另有并行的启动、计时和侧栏调整，已保留，以下旧记录也保留。未对实际游戏目录执行移动、卸载或登录操作。

## 已验证结果

`swift build -c release --disable-automatic-resolution`：`Build complete!`。按 `UI_REFERENCE.md` 使用新建、隔离的 launcher-ui 临时主目录执行 `swift test --disable-automatic-resolution`，最终 `Executed 78 tests, with 0 failures (0 unexpected)`，包含 `testGameFoldersSurviveDisconnectRepairAndUninstall` 和 `testRender`。早先外部测试路径含 /tmp 别名，改用 realpath；并行修改期间一次侧栏离屏渲染有 41 项断言失败，最后全量复测通过。

## 下一步精确行动

1. 本轮需求已完成，无待修测试。继续时先核对当前文件，勿覆盖并发改动。
2. 如需要实机验收，用可丢弃的测试游戏和备份盘，确认迁移后重新打开、分别断开程序或数据盘、点击开始游戏、对应字段标红、挂回后恢复。
3. 仅在明确确认后测试实际移入废纸篓；核对保留存档和其他游戏数据。尚未用真实外置盘验证跨卷迁移或真实游戏启动。

## 踩坑与红线备忘

路径为父目录，只移动当前游戏的子目录。不能把断盘当成未安装，不要放宽符号链接或安装记录校验。离线无法确认应用时只清除本地记录；在线卸载保留存档及设置。不要用真实账户或游戏包跑自动测试。不要清空 .build。

---

# 2026-12-30 · 启动游戏、游玩计时与两个菜单精简（待构建验证）

## 目标与完成标准

点击「开始游戏」应打开已验证的游戏应用。确认启动后按钮从 00:00:00 计时，点上方版本号在「游戏详情」看本次/上次及累计游玩时长，退出停止并保存。启动失败不累计。移除主按钮右侧的「Apple 账号」和启动器设置内的「展开游戏列表」，保留设置账号页与主界面展开入口。

## 已完成改动

- 非 Git 工作树。`Sources/mhyPlayCore/mhyRuntime.swift`：保留安装记录、入口、容器及环境校验，改为 NSWorkspace 打开指定 .app，等待系统启动完成并核对实际应用。防止启动中、运行中重复拉起。
- `Sources/mhy/mhyGameLibrary.swift`、新增 `mhyPlayTime.swift`：按游戏监听返回应用退出，单调时钟计时，按商品编号在 PlayTime 目录原子保存。启动器正常退出时保存当前快照；启动器不运行期间不追踪。可注入测试游戏目录。
- `Sources/mhy/mhyLauncher.swift`、`mhyPreferencesView.swift`：主按钮显示实时计时，再点切回游戏；版本号详情显示记录，移除两个重复入口。
- `Tests/LauncherUITests/PlayTimeTests.swift` 与 `LocalInstallTests.swift`：增加格式、重复开始、停止、快速退出及自制 AppKit 测试应用的完整启动/退出/重新读档测试。

## 已验证结果

仅静态检查通过：源文件有 NSWorkspace、按进程计时、详情和退出保存，已移除两个指定控件，设置账号页仍在。`swift build --disable-automatic-resolution` 及隔离 `swift test --disable-automatic-resolution` 均被 Auto Mode 审批请求 HTTP 400 拦截，各重试一次仍未执行，不是 Swift 编译结果。尚未构建、运行测试或验证真实游戏，不能断言解决具体游戏的启动问题。

## 下一步精确行动

1. 请用户切到 `default` 或 `acceptEdits` 权限模式。核对磁盘上的当前文件，期间有其他工作在修改安装路径、菜单和版本查询，保留这些变更。
2. 项目根执行 `ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) && CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" swift test --disable-automatic-resolution`，检查新增 `testStartGameTracksTheLaunchedApplicationUntilExit` 和 `PlayTimeTests`，修复实际报错，再 `swift build -c release --disable-automatic-resolution`。留意自制 AppKit 程序在 Launch Services 下的路径、环境及退出通知。
3. 请用户在新构建上点击开始和版本号验收，若特定游戏失败，请获取脱敏错误与游戏名称，区分启动请求失败、秒退和应用自身兼容性。

## 踩坑与红线备忘

原代码直接用 Process 执行包内入口并丢弃 stderr，成功创建进程不代表 GUI 初始化成功。不要为兼容性放宽安装和路径校验。使用全新隔离测试目录，不读取日常账号、运行真实下载、解密或启动未授权应用，不要清空 .build。以下是历史记录。

# 2026-12-30 · 每次打开检查账号版本，精简获取游戏弹窗

## 目标与完成标准

每次打开启动器都查询已选账号的可用游戏版本，去掉「尚未检查账号版本」；删除「获取游戏」里以「原版 IPA 保存到…」开头的说明。保留手动检查、选择本地 IPA、安装确认和下载任务页实际进度提示。

## 已完成改动

- 无 Git 工作树。`Sources/mhy/mhyGameLibrary.swift`：根视图原有 `.task` 调用 `refresh()`，本地扫描后优先检查当前游戏，再串行检查其余游戏。没有选择账号则只显示本地状态；自动查询不逐个弹窗，不发起下载。失败显示「账号版本检查失败」，单个失败不影响其他游戏；更换账号清掉旧结果，取消或账号变化丢弃在途返回。仅窗口激活时重扫本地，不重复查询。
- `Sources/mhy/mhyPreferencesView.swift`：删除「获取游戏」弹窗的保存路径及导入说明，收紧两种账号状态的弹窗高度。`mhyDownloadPage.swift` 的「正在保存 IPA」任务进度文案属于另一页，未改。
- `Tests/LauncherUITests/LocalRenderTests.swift` 新增重复启动、优先顺序、失败继续、无账号与账号变更的离线模拟用例；`UI_REFERENCE.md` 已同步启动行为。上一轮本地安装适配和白标已保留。

## 已验证结果

- 新建 `launcher-ui.XXXXXX` 隔离主目录，按 `UI_REFERENCE.md` 设置 `CFFIXED_USER_HOME` 和 `MHY_RENDER_DIR` 后运行 `swift test --disable-automatic-resolution`：`Executed 46 tests, with 0 failures (0 unexpected)`；17 张样图，仍有设置页离屏 `FocusState` 警告。`testEveryOpeningChecksSelectedGameFirstWithoutAlertsOrDownloads` 通过。
- `swift build -c release --disable-automatic-resolution`：`Build complete!`。Debug、Release 均已刷新。未连接真实 Apple 账号、未实窗启动或下载游戏。

## 下一步精确行动

1. 以上两项已完成。若继续，先读取本记录，核对 `mhyGameLibrary.swift:158` 和 `mhyPreferencesView.swift:468`，仅按用户新反馈排查。
2. 若需真人账号验收，由用户重启 `.build/release/mhy`，观察当前游戏优先、其他游戏依次更新，以及手动检查反馈；不要索取凭据或访问账号数据。
3. 如遇慢网络下操作受阻，检查启动串行查询期间 `account.busy` 的共享状态；如需调整，先用模拟慢响应覆盖，不用真实账号做自动测试。

## 踩坑与红线备忘

启动自动检查是用户本轮新要求，覆盖旧记录中「启动只扫描本地」的描述。仅改获取弹窗，不要删除安装清理提示或把下载页的实际保存阶段误判成残留。静态样张不能证明线上查询有效；不要执行解密流程。以下为历史记录。

---

# 2026-12-30 · 本地 IPA 安装适配与左上角白标

## 目标与完成标准

修复手动从 `Downloads/dump` 安装未加密 ARM64 iOS 真机包时报「此 IPA 没有 macOS 或 Mac Catalyst 运行入口。」；侧栏使用透明白标，Dock 保持彩色。验证实际安装、注册、签名、载入嵌入框架及异常时保留旧安装；无真实游戏兼容性承诺。

## 已完成改动

- 非 Git 工作树。`mhyRuntime.swift`、`mhyMachO.swift`、`mhyCatalyst.swift`、`mhyGameLibrary.swift`：按本地 PlayCover 参考补回手动导入的暂存适配，分离安装与启动检查。识别真机、传统版本命令、通用架构与嵌入代码，使用本机开发工具适配及本地签名，验证通过才替换并注册。未接入自动下载后处理，未改账号或解密代码。
- `mhyLauncher.swift` 独立加载 `Assets/sidebar-mark.png`。从已有图案主体生成透明底白标，原图与 Dock 不变。未确认首页白标原文件。`mhyPreferencesView.swift`、`UI_REFERENCE.md` 更新条件和证据。
- 新增 `MachOTests.swift`、`LocalInstallTests.swift`，调整 `LocalRenderTests.swift`、`DockIconTests.swift`。Debug 和 Release 已更新。

## 已验证结果

- 原工程隔离基线 40 项通过；自制 iOS 程序在旧安装器复现原报错。修复后由本机 iPhoneOS SDK 编译的程序及通用架构框架安装、注册成功，两个镜像均实测 `MACCATALYST`，签名验证通过，测试进程载入框架并以 0 退出。含模拟保护标记的更新被拒绝，旧安装和 IPA 保留。
- 按 `UI_REFERENCE.md` 新建隔离用户目录后执行 `swift test --disable-automatic-resolution`。独立构建通过，默认 Debug 初测 `Executed 45 tests, with 3 failures`，原因是旧 XCTest 内嵌资源没有新白标。仅备份并重新生成该测试产物后 `Executed 45 tests, with 0 failures (0 unexpected)`，17 张样图，原有设置页离屏 `FocusState` 警告仍在。`swift build -c release --disable-automatic-resolution` 输出 `Build complete!`；Debug、Release 和 XCTest 中两张图都与源文件一致。

## 下一步精确行动

1. 用户实测请退出旧进程并使用 `.build/release/mhy`，手动选择已授权、未加密的本地包。按现有规则安装注册成功会清理选中的 IPA 及匹配原件，需要留存请事先单独备份。
2. 若真实游戏无法启动，先区分平台适配、签名、注册、启动时依赖问题。仅收集脱敏错误，勿读取账号目录。没有移植 PlayTools，未测试真实游戏或联网流程。
3. 若白标轮廓仍有差异，用用户提供的原版左上角截图比对。勿将兼容版白标描述为原版前端导出。

## 踩坑与红线备忘

注意目录别名，枚举后沿用受管父目录。不要放宽启动校验、跟随链接、改动受保护包或执行下载后解密流程。不要清空整个 `.build`，其中另有旧源码备份。以下记录仅供参考。

---

# 2026-12-30 · 获取游戏、检查更新与 Dock

## 目标与完成标准

「获取游戏」打开时能识别启动后新放入 `Downloads/dump` 的已授权本地包；只保留「检查更新」并按当前 Apple 账号返回的版本判断；只缩小 Dock 图案，不改侧栏。自动移除 FairPlay 保护不在本次实现或验证范围内。

## 已完成改动

- 项目不是 Git 工作树。核对时发现上一份记录早于当前源码：菜单已有单入口、Dock 原占比 80%，并已有本轮未接入或验证的其他下载处理代码。不能根据旧记录推断当前下载行为。
- `mhyPreferencesView.swift`、`mhyGameLibrary.swift`：弹窗打开时重新扫描，扫描中不提供默认下载按钮，不自动执行安装。按受管目录与文件名重建路径再校验，拒绝链接。`mhyDownloads.swift` 补入 Foundation。
- `mhyLauncher.swift`、`mhyGameLibrary.swift`：保留唯一 Apple 账号检查入口，等待登录验证时禁用，账号变更时丢弃旧结果。修正版本比较和提示。`mhyDockIcon.swift`：256×256 原图绘制到 342×342 透明画布，四边各 43 像素。
- 更新 `DockIconTests.swift`、`UpdateCheckTests.swift`、`LocalRenderTests.swift` 及 `UI_REFERENCE.md`。

## 已验证结果

- 在临时 SwiftPM 副本中移除服务资源、使用不联网的服务替身，并排除实际下载与安装操作。新建隔离用户目录，设置 `CFFIXED_USER_HOME` 和 `MHY_RENDER_DIR` 后运行 `swift test --disable-automatic-resolution`。不是原项目完整构建。
- 初次编译 `cannot find type 'URL' in scope`；补 Foundation 后通过。新增本地扫描用例一度失败（`nil`、`获取游戏`），修复目录别名后连续两次 `Executed 40 tests, with 0 failures (0 unexpected)`，每次 17 张离屏图。设置页仍有 `FocusState` 离屏警告。未重建原项目发布产物，未运行真实账号、下载、安装、Dock 实窗或游戏。

## 下一步精确行动

1. 需要实窗验收时先确认离线环境及待测版本，勿把旧 `.build` 产物当作这次修改。
2. 对照真实 Dock、侧栏图标和打开获取窗口时的扫描状态。只用自有、可直接安装的测试包。
3. 若要继续测版本反馈，优先用模拟响应验证账号失效及目录未同步提示，不读取真实账号数据。

## 踩坑与红线备忘

`/tmp` 与 `/private/tmp` 可能是同一目录的不同写法；不要放宽受管路径检查或跟随链接。静态样张不证明按键、焦点或最终安装成功。不要执行或接入移除加密保护的代码。以下保留先前记录，仅作历史参考。

---

# 历史记录 · 界面与本地清理

## 目标与完成标准

在本机 SwiftPM 兼容版中核对 `1.20.1.392` 的界面资源，完善独立任务页、品牌按钮、动态背景和本地安装包安全清理。下载等待只做静态分析，不登录、不联网下载、不实际安装。所有启动器管理的数据以 `~/Library/Application Support/miHoyoLauncher` 为根。完整证据与边界见 `UI_REFERENCE.md`。

## 已完成改动

- 项目不是 Git 工作树，无分支或提交。旧记录早于独立下载页、品牌图标、视频播放与清理逻辑的落地。本轮先复核这些已有能力，基线隔离测试 23 项通过。
- `mhyLauncher.swift`：原版同字节品牌图标显示为 48×48，与列表对齐，Dock 复用。任务页保留侧栏、设置和快捷键。已核对 `launcher.exe` 与 `HYP.exe` 中的图标，未运行参考程序。
- `mhyDownloadPage.swift`、`mhyProgress.swift`、`mhyGameLibrary.swift`：计时随任务保留，区分列表同步、缺少进度、零字节、传输、保存与安装。30 秒提示只针对传输相关阶段，不据此判失败。未修改服务 API、轮询间隔或截止时间。
- `mhyMotionBackground.swift`、`mhyWebPSequence.swift`、`mhyMedia.swift`、`mhyPreferencesView.swift`：视频优先；补充多帧 WebP 实际解码、帧间隔和循环，应用重新激活或新图进入缓存后复查候选，设置可打开当前游戏背景目录。
- `mhyPaths.swift`：检查主目录起的路径各级、拒绝非本地 URL 与路径跳转。`mhyDownloads.swift`、`mhyGameLibrary.swift`、`mhyPackageCleanup.swift`：自动接续只接受与本次原件 ID 和版本核对一致的本地安装包。仅安装注册验证通过后清理所选包与匹配原件，不遍历删除目录。
- `Tests/LauncherUITests`：补充单调计时、双帧 WebP、实际根视图任务样张、路径与原件匹配断言。清理测试改为与首次写入的二进制 plist 字节比较，避免重复序列化的字典顺序导致误报。

## 已验证结果

- Swift 6.4.4，arm64 macOS。按 `UI_REFERENCE.md` 的新建隔离目录方法运行 `swift test --disable-automatic-resolution`。中间一次清理测试出现 `XCTAssertEqual failed: ("152 bytes") is not equal to ("152 bytes")`，调整夹具后连续三个独立目录均为 `Executed 27 tests, with 0 failures (0 unexpected)`，未跳过离屏测试。
- `swift build -c release --disable-automatic-resolution` 输出 `Build complete!`，产物 `.build/release/mhy`。离屏样张 17 张，其中 13 张 1280×720；在转为 8 位 sRGB 后核对了整页任务轨道、等待与传输填充差异。离屏设置控件仍有 `Accessing FocusState's value outside of the body of a View` 警告，不能用静态样张验证键盘焦点。
- 未实际启动客户端、访问账号或下载服务，未安装游戏；没有实窗交互和实际播放器端到端验收。测试仅使用临时隔离用户目录、合成数据与本地 UI 素材。

## 下一步精确行动

1. 若需要继续对齐，先由用户提供同一游戏、同缩放的原版主页、菜单与下载中截图，遮挡账号和个人目录。没有原版截图不能宣称 1:1。
2. 在明确允许的离线实窗环境验证 Esc 与侧栏优先级、收起重进、设置焦点、可见性变化和本地动态背景的播放器首帧。常规启动会主动请求资讯及版本信息。
3. 如果继续诊断等待，只使用不含账号、凭据和真实链接的模拟状态，覆盖列表无匹配、重复版本、无进度、零字节与终态差异。没有真实证据时不声称服务死锁或接入成功。

## 踩坑与红线备忘

- `feapp.dat` 只读公开目录，WebP 后缀不能证明原神背景有多帧。不要执行原版程序、解密资源或将素材发往外部。
- 原版受保护 IPA 只保存；不做自动解密。仅对已授权、可直接安装的本地包执行安装逻辑，失败或取消不清理。路径约束针对启动器管理的数据，不是对任意第三方进程或系统缓存的沙盒保证。
- 不要在日常用户目录运行样张导出；不得把账号、凭据或个人路径写入记录。不要使用 16 位 Display P3 位图的原始分量直接判定 8 位 sRGB 金色。
