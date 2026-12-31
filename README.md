# 米哈游启动器 macOS 版

面向 Apple Silicon Mac 开发的原生版本米哈游启动器。使用 SwiftUI 和 AppKit 构建，集中管理游戏版本、安装任务、启动设置和本地数据，不依赖任何外部工具完成游戏下载安装砸壳游玩，游戏均为 iPhone/iPad App 版本，内置 PlayCover 运行 Mac Catalyst 游戏，只需要登陆一个中国大陆地区的 Apple 账号（且此账号购买了所需要游玩的游戏）即可直接从 Apple 服务器下载最新版本的 ipa 文件，自动砸壳并安装在本机上，支持 PlayCover 4.0+ 引入的插件功能，可导入第三方提供的桌面模式（PC UI），此客户端对 PlayCover 的游戏默认分辨率和可调整窗口模式进行了适配，以让游戏本体有了 macOS 原生 app 的操作体验。所有游戏均支持游戏手柄，同时兼容第三方开源桌面模式（PC UI）。

> 本项目与米哈游、HoYoverse 和 Apple 均无官方关联。游戏目录中有入口，不代表该游戏已在 macOS 上通过兼容性测试。请仅使用你有权使用的账号、软件和素材，并遵守相关服务条款。

## 功能

- **游戏库**：查看版本、公告和活动，切换动态或静态背景。可分别设置背景切换和资讯轮播间隔。
- **账号与版本**：启动时读取本地版本缓存，不批量联网查询。点击或用方向键选择游戏后，只查询该游戏的账号可用版本。获取游戏时优先处理下载，有更新时仍可选择启动已安装的版本。
- **安装与数据**：查看任务进度，检查游戏程序与数据路径。首次安装检测到已有游戏数据时，可选择是否迁移。
- **窗口与显示**：按游戏保存分辨率、长宽比和缩放。默认使用可调整窗口、自由比例；支持手动最大化和 macOS 原生全屏。
- **性能与输入**：内置 PlayTools，提供中文 Metal 性能菜单及「显示」「指标」「性能分析」配置页。可按游戏管理桌面模式插件，无需另装 PlayCover。

当前目录包含《原神》《崩坏：星穹铁道》《绝区零》《崩坏3》《崩坏：因缘精灵》和《星布谷地》。实际可用性取决于游戏发行状态、账号地区、游戏版本和系统环境。

## 从源码构建

| 项目 | 要求 |
| --- | --- |
| 硬件 | Apple 芯片 Mac（`arm64`），随包本地服务为 ARM64 可执行文件 |
| 系统 | macOS 14.0 或更高版本 |
| 开发工具 | Xcode、Swift Package Manager，支持 Swift tools 5.10 或更高版本。安装集成测试另需 iPhoneOS SDK |

在项目根目录执行：

```sh
swift build -c release --disable-automatic-resolution --product miHoYoLauncher
```

构建成功后启动：

```sh
.build/release/miHoYoLauncher
```

开发时可使用 `swift run miHoYoLauncher`。这两种启动方式都会运行真实应用，可能访问网络并读写当前用户的启动器数据。只想验证代码时，请使用下方的隔离测试。

**不要只复制可执行文件。** SwiftPM 会在构建产物旁生成资源包，包含界面素材、本地服务和 PlayTools。单独移动可执行文件可能导致资源加载失败。上述命令不生成独立的 `.app` 或 `.dmg`。

## 首次使用

1. **登录 Apple 账号**。没有可用账号时，启动器会先显示登录窗口。按提示完成双重认证。这里使用的是 App Store 账号，不是游戏通行证。当前国服目录的更新检查需要中国大陆商店账号。
2. **选择游戏**。在侧栏选择游戏，查看当前账号可用的版本和本地安装状态。安装前请确认磁盘空间充足，并单独备份需要保留的安装包和存档。
3. **调整游戏设置**。在游戏选项中打开「游戏设置」，按需设置「设备与窗口」「游戏路径」和「鼠标」。选择「检查安装」可核对程序与数据目录。
4. **启动游戏**。点击「开始游戏」。如果已安装的游戏仍使用旧版组件，先退出游戏，再到「游戏设置」确认「更新 PlayTools」。更新组件会对受管游戏副本重新进行本地签名。

### 常用设置

| 想要的效果 | 操作 |
| --- | --- |
| 铺满桌面可用区域，保留菜单栏和 Dock | 使用「可调整窗口」和「自由」比例，在 macOS 中手动最大化 |
| 启动时进入独立全屏空间 | 在「设备与窗口」中打开「全屏启动」 |
| 查看帧率和 GPU 耗时 | 打开「性能面板」后重启游戏，在游戏菜单栏选择「性能面板 → 显示配置面板 → 指标」 |
| 更换 Apple 账号 | 打开「启动器设置 → Apple 账号」，登录或选择其他账号 |

机型选项不会改变 Mac 的实际硬件，也不能保证解锁特定帧率。插件会在游戏进程内运行，请仅启用来源可信、与你的游戏版本兼容的插件。

### 第三方插件

- [桌面模式(原神、绝区零)](https://github.com/hauntek/PlayCoverUnityDesktopMode)
- [桌面模式(崩坏:星穹铁道)](https://github.com/buerstrd/HSR-PlayTools)
- 其他

## 数据与备份

默认数据目录为 `~/Library/Application Support/miHoyoLauncher/`。在访达中按 `⌘⇧G`，粘贴该路径即可打开。

| 相对路径 | 用途 |
| --- | --- |
| `Applications/` | 默认游戏程序目录 |
| `Containers/` | 默认游戏数据目录，可能包含本地存档 |
| `Preferences/`、`Settings.plist` | 各游戏偏好与启动器设置 |
| `PlayCover/Installations/` | 受管游戏的安装记录 |
| `PlayTools/` | 运行时配置、插件和加载状态 |
| `Downloads/`、`Media/` | 安装包工作目录与主页媒体缓存 |
| `Accounts/` | 本地服务的账号数据，可能含敏感会话信息 |

- **下载中误删 IPA**：如果只是本地保存中的临时文件丢失，启动器会尝试从缓存重新保存一次。若下载服务报告 `missing_package`，启动器会核对游戏、版本和任务，清理能确认的失效记录并自动重新下载一次。取消下载不会触发重试。
- **安装前**：安装验证成功后，启动器会清理本次使用的安装包和匹配的同版本原版 IPA。需要保留的文件请提前复制到工作目录之外。
- **卸载前**：先退出游戏，并以「游戏设置 → 游戏路径」中显示的实际目录为准备份。确认卸载后，游戏程序、对应的数据目录（含本地存档）和该游戏的 `Preferences/<包名>.plist` 会移入废纸篓。`Preferences/` 仅在清空后移除，不影响其他游戏。选择「清除记录」不会删除游戏文件或偏好设置。
- **反馈问题时**：请提供 macOS 版本、芯片型号、复现步骤和脱敏后的报错。不要上传 `Accounts/`、完整设置文件、账号凭据、验证码或存档。

启动器与内置服务通过本机回环地址 `127.0.0.1` 通信。账号登录、商店查询、下载以及加载在线资讯和背景仍需要访问外部服务。

## 开发与测试

| 目录 | 内容 |
| --- | --- |
| [`Sources/mhy`](Sources/mhy) | SwiftUI 界面、AppKit 窗口、游戏库与任务交互 |
| [`Sources/mhyCore`](Sources/mhyCore) | 本地服务管理、商店与下载客户端 |
| [`Sources/mhyPlayCore`](Sources/mhyPlayCore) | 安装记录、Mac Catalyst 运行环境、窗口设置与 PlayTools 集成 |
| [`Sources/mhyStorage`](Sources/mhyStorage) | 数据目录与路径校验 |
| [`Tools`](Tools) | 运行时构建脚本、窗口组件和本地服务补丁 |
| [`Tests`](Tests) | 单元测试、界面渲染测试与隔离测试应用 |

每次运行测试都应新建隔离目录，避免使用日常账号和游戏数据：

```sh
ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) &&
  CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" \
  swift test --disable-automatic-resolution
```

只验证窗口布局与 Metal 配置面板时，可将最后一行改为：

```sh
  swift test --disable-automatic-resolution --filter 'testResizableWindow|testBundledWindowComponentLocalizesMetalMenu'
```

部分测试需要可用的图形会话和 Metal 设备。界面样张输出至 `$ui_home/render`。隔离测试使用自制应用，不能代替具体游戏的兼容性验证。更多界面行为和复核方法见 [UI_REFERENCE.md](UI_REFERENCE.md)。

## 许可证与第三方组件

Copyright (c) 2026 sylker。主项目原创代码采用 [GNU GPL 第 3 版（仅限此版本）](LICENSE)，即 `GPL-3.0-only`。第三方代码、二进制文件和素材不因随项目提供而改用本许可。

- **PlayCover**：仓库保留了 [PlayCover 的 GPLv3 许可文本](PlayCover-LICENSE)。
- **PlayTools / AKInterface**：随包修改版按其 [GNU AGPLv3 许可](Sources/mhyPlayCore/Resources/PlayTools/LICENSE) 提供。上游版本、修改说明及重建方式见 [NOTICE](Sources/mhyPlayCore/Resources/PlayTools/NOTICE)，对应源码见 [Source.tar.gz](Sources/mhyPlayCore/Resources/PlayTools/Source.tar.gz)。
- **Appleseum**：项目包含本地服务及[账号名称相关补丁](Tools/appleseum-account-name.patch)。补丁不等同于完整服务源码。再分发前请另行核实服务及其依赖的许可证和对应源码要求。
- https://github.com/DrWhax/unfairplay
- https://github.com/majd/ipatool
- **商标与素材**：游戏名称、标志、图标、图片、视频及其他第三方内容的权利归各自权利人所有。本项目不授予这些内容的商标或素材使用权。

本项目仅作为个人学习使用，如有侵权请联系邮箱: sylker@qq.com 及时删除！
