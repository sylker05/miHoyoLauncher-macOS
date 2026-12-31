# 米哈游启动器 macOS 版

面向 Apple Silicon Mac 开发的原生米哈游游戏启动器，使用 SwiftUI 与 AppKit 构建。集中管理游戏版本、下载安装、运行设置和本地数据，内置 PlayCover / PlayTools 运行时与 Appleseum 本地下载服务，无需依赖额外工具即可完成游戏下载、砸壳、安装与启动。

游戏本体来自 iPhone / iPad 版本的 App Store IPA。登录一个已购买相应游戏的中国大陆地区 Apple 账号后，启动器可直接从 Apple 服务器获取最新版本，并在本机完成解密、安装和 PlayTools 注入。支持 PlayCover 4.0+ 插件机制，可导入第三方桌面模式（PC UI）插件，并针对默认分辨率、可调整窗口和全屏模式做了适配。游戏均支持手柄输入。

> **免责声明**：本项目与米哈游、HoYoverse 及 Apple 均无任何官方关联。“游戏目录中有入口”不代表该游戏已在 macOS 上完成兼容性测试。请仅使用你有合法使用权的账号、软件和素材，并遵守相关服务条款。

## 目录

- [界面预览](#界面预览)
- [功能特性](#功能特性)
- [系统要求](#系统要求)
- [运行与打包](#运行与打包)
- [首次使用](#首次使用)
- [常用设置](#常用设置)
- [数据与备份](#数据与备份)
- [常见问题](#常见问题)
- [第三方插件](#第三方插件)
- [开发与测试](#开发与测试)
- [许可证与第三方组件](#许可证与第三方组件)

## 界面预览

### 登录与游戏库

| 登录 Apple 账号 | 游戏库：已安装（原神） |
| --- | --- |
| ![登录 Apple 账号](docs/images/0.png) | ![游戏库：原神](docs/images/1.png) |

| 游戏库：未安装（绝区零） | 游戏库：已安装（崩坏：星穹铁道） |
| --- | --- |
| ![游戏库：绝区零](docs/images/2.png) | ![游戏库：崩坏星穹铁道](docs/images/11.png) |

### 游戏获取与安装

| 获取游戏 | 下载与保存 |
| --- | --- |
| ![获取游戏](docs/images/3.png) | ![下载与保存](docs/images/4.png) |

| 砸壳处理 | 安装到 Applications |
| --- | --- |
| ![砸壳处理](docs/images/5.png) | ![安装到 Applications](docs/images/6.png) |

### 插件管理

| 崩坏：星穹铁道桌面模式插件 | 原神桌面模式插件 |
| --- | --- |
| ![崩坏星穹铁道插件管理](docs/images/7.png) | ![原神插件管理](docs/images/8.png) |

### 设置与运行效果

| 启动器设置 | 游戏运行实机画面 |
| --- | --- |
| ![启动器设置](docs/images/9.png) | ![游戏运行画面](docs/images/10.png) |

### 演示视频

<video controls width="100%" src="docs/images/12-demo.mp4"></video>

如果视频未在页面中直接播放，可[点击打开演示视频](docs/images/12-demo.mp4)。

## 功能特性

- **原生界面**：使用 SwiftUI 与 AppKit 构建，支持深色主题、主界面动态/静态背景及资讯轮播。
- **游戏库管理**：查看游戏版本、公告和活动；支持《原神》《崩坏：星穹铁道》《绝区零》《崩坏3》《崩坏：因缘精灵》和《星布谷地》，实际可用性取决于游戏发行状态、账号地区、游戏版本及系统环境。
- **账号与版本**：
  - 没有可用 Apple 账号时，启动时显示专门的登录窗口，登录成功前不会进入主界面。
  - 登录时按需刷新 Apple 账号姓名并显示账号名，而非直接显示手机号或邮箱。
  - 启动时优先读取本地版本缓存，不批量联网查询；选择游戏后只查询当前游戏的账号可用版本。
  - 获取游戏时可选择商店区域与版本号，版本号列表会按需加载最新可用版本。
- **下载与安装**：
  - 下载过程显示保存、砸壳、安装等阶段及实时进度，返回主界面后任务可在后台继续。
  - 安装完成后会自动检测本机已有的 `com.miHoYo.*` 游戏数据，并询问是否迁移；优先使用 `~/Library/Containers` 中的数据。
  - 安装成功后清理本次使用的安装包及匹配的同版本原版 IPA，避免重复占用空间。
- **窗口与显示**：按游戏保存分辨率、长宽比与缩放；默认使用可调整窗口和自由比例，支持手动最大化、macOS 原生全屏及全屏启动。
- **性能与输入**：内置 PlayTools，提供中文 Metal 性能菜单及「显示」「指标」「性能分析」配置页；支持游戏手柄和第三方桌面模式插件。
- **插件管理**：在启动器中直接查看、启用、停用、移除或导入桌面模式插件，无需额外安装 PlayCover。

## 系统要求

| 项目 | 要求 |
| --- | --- |
| 硬件 | Apple 芯片 Mac（`arm64`） |
| 系统 | macOS 14.0 或更高版本 |
| 开发工具 | Xcode、Swift Package Manager，Swift tools 5.10 或更高版本 |
| 附加要求 | 安装集成测试需要 iPhoneOS SDK；下载游戏需要中国大陆地区 Apple 账号及对应游戏的购买记录 |

## 运行与打包

### 直接运行

开发调试使用：

```sh
swift run miHoYoLauncher
```

### 打包成 `.app`

使用打包脚本，脚本会自动完成 `swift build` 构建、复制资源包、生成图标并签名：

```sh
Tools/package_app.sh
```

产物位于：

```text
dist/米哈游启动器 macOS 版.app
```

需要 Developer ID 签名时传入身份：

```sh
SIGN_IDENTITY="Developer ID Application: 你的名字 (TEAMID)" Tools/package_app.sh
```

需要压缩分享 `.app` 时：

```sh
ditto -c -k --keepParent "dist/米哈游启动器 macOS 版.app" "dist/米哈游启动器-macOS.zip"
```

> 运行真实应用可能访问网络并读写当前用户的启动器数据。仅验证代码时请使用下方隔离测试环境。

## 首次使用

1. **登录 Apple 账号**：没有可用账号时启动器会先显示登录窗口，请按提示完成登录及双重认证。这里使用的是 App Store 账号，不是游戏通行证；当前国服目录的更新检查需要中国大陆商店账号。
2. **选择游戏**：在侧栏选择游戏，查看当前账号可用版本和本地安装状态；安装前请确认磁盘空间充足。
3. **获取游戏**：点击「获取游戏」，选择版本号与商店区域后开始下载。首次安装完成后，如果检测到本机旧游戏数据，可按提示决定是否迁移。
4. **调整游戏设置**：在「游戏设置」中配置「设备与窗口」「游戏路径」「鼠标」「手柄」等选项；也可通过「检查安装」核对程序与数据目录。
5. **启动游戏**：点击「开始游戏」。如果游戏使用旧版组件，请先退出游戏，再到「游戏设置」确认更新 PlayTools；更新组件会对受管游戏副本重新进行本地签名。

### 常用设置

| 想要的效果 | 操作 |
| --- | --- |
| 铺满桌面可用区域，同时保留菜单栏和 Dock | 使用「可调整窗口」与「自由」比例，并在 macOS 中手动最大化 |
| 启动时进入独立全屏空间 | 在「设备与窗口」中打开「全屏启动」 |
| 查看帧率和 GPU 耗时 | 打开「性能面板」并重启游戏，在游戏菜单栏选择「性能面板 → 显示配置面板 → 指标」 |
| 更换 Apple 账号 | 打开「启动器设置 → Apple 账号」，登录或切换账号 |

机型选项不会改变 Mac 的实际硬件，也不能保证解锁特定帧率。插件运行在游戏进程内，请仅启用来源可信且与游戏版本兼容的插件。

## 数据与备份

默认数据目录为：

```text
~/Library/Application Support/miHoyoLauncher/
```

在访达中按 `⌘⇧G`，粘贴上述路径即可打开。

| 相对路径 | 用途 |
| --- | --- |
| `Applications/` | 默认游戏程序目录 |
| `Containers/` | 默认游戏数据目录，可能包含本地存档 |
| `Preferences/`、`Settings.plist` | 各游戏偏好设置与启动器设置 |
| `PlayCover/Installations/` | 受管游戏的安装记录 |
| `PlayTools/` | 运行时配置、插件和加载状态 |
| `Downloads/`、`Media/` | 安装包工作目录与主页媒体缓存 |
| `Accounts/` | 本地服务的账号数据，可能包含敏感会话信息 |

- **下载中误删 IPA**：若只是本地保存阶段的临时文件丢失，启动器会尝试从服务缓存重新保存一次；若下载服务报告 `missing_package`，会核对游戏、版本和任务，清理能够确认的失效记录并自动重试一次。取消下载不会触发重试。
- **安装前清理**：安装验证成功后，启动器会删除本次使用的安装包和匹配的同版本原版 IPA，需要保留的文件请提前复制到工作目录之外。
- **卸载前备份**：请先退出游戏，并以「游戏设置 → 游戏路径」中显示的实际目录为准进行备份。确认卸载后，游戏程序、对应数据目录（含本地存档）以及 `Preferences/<包名>.plist` 会移入废纸篓；选择「清除记录」不会删除游戏文件或偏好设置。
- **反馈问题时**：请提供 macOS 版本、芯片型号、复现步骤和脱敏后的报错信息。不要上传 `Accounts/`、完整设置文件、账号凭据、验证码或存档。

启动器与内置服务通过本机回环地址 `127.0.0.1` 通信；账号登录、商店查询、下载以及加载在线资讯和背景仍需要访问外部服务。

## 常见问题

### 为什么版本号一开始显示 `-`？

点击「获取游戏」后需要先点击「版本号」加载当前账号可用的版本；加载成功前「开始下载」保持禁用，选中可用版本后才能开始下载。这样可避免在版本信息未就绪时直接发起下载。

### 提示“请先在苹果商店获取该游戏后才能获取版本号”？

该提示表示当前 Apple 账号的商店区域下没有查询到该游戏的可用版本，通常是账号尚未购买该游戏、账号地区与所选商店区域不一致，或游戏未在当前区域上架。请确认账号已购买游戏且「商店区域」与账号地区一致。

### 为什么启动时没有立刻显示最新版本？

启动器会先读取本地版本缓存并快速进入主界面，再在选中游戏时按需联网检查该游戏的可用版本，避免启动时串行请求全部游戏导致等待。

### 启动器会使 Mac 变卡或显示异常吗？

游戏通过 PlayTools 在独立进程中运行，退出启动器后后台下载服务也会结束。若遇到画面或输入异常，请先确认游戏版本、PlayTools 组件和第三方插件均相互兼容。

## 第三方插件

- [桌面模式（原神、绝区零）](https://github.com/hauntek/PlayCoverUnityDesktopMode)
- [桌面模式（崩坏：星穹铁道）](https://github.com/buerstrd/HSR-PlayTools)
- 其他兼容 PlayCover 4.0+ 的插件

## 开发与测试

| 目录 | 内容 |
| --- | --- |
| [`Sources/mhy`](Sources/mhy) | SwiftUI 界面、AppKit 窗口、游戏库与任务交互 |
| [`Sources/mhyCore`](Sources/mhyCore) | 本地服务管理、商店与下载客户端 |
| [`Sources/mhyPlayCore`](Sources/mhyPlayCore) | 安装记录、游戏运行环境、窗口设置与 PlayTools 集成 |
| [`Sources/mhyStorage`](Sources/mhyStorage) | 数据目录与路径校验 |
| [`Tools`](Tools) | 运行时构建脚本、窗口组件、本地服务补丁与诊断工具 |
| [`Tests`](Tests) | 单元测试、界面渲染测试与隔离测试应用 |

每次运行测试都应新建隔离目录，避免使用日常账号和游戏数据：

```sh
ui_home=$(mktemp -d /private/tmp/launcher-ui.XXXXXX) &&
  CFFIXED_USER_HOME="$ui_home" MHY_RENDER_DIR="$ui_home/render" \
  swift test --disable-automatic-resolution
```

只验证窗口布局与 Metal 配置面板时，可将最后一行替换为：

```sh
  swift test --disable-automatic-resolution --filter 'testResizableWindow|testBundledWindowComponentLocalizesMetalMenu'
```

部分测试需要可用的图形会话和 Metal 设备。界面样张输出至 `$ui_home/render`。隔离测试使用自制应用，不能代替具体游戏的兼容性验证。更多界面行为和复核方法见 [UI_REFERENCE.md](UI_REFERENCE.md)。

版本号查询性能可通过诊断脚本验证：

```sh
python3 Tools/version_lookup_probe.py --app-id 1143402987 --limit 30
```

## 许可证与第三方组件

Copyright (c) 2026 Sylker。主项目原创代码采用 [GNU GPL 第 3 版（仅限此版本）](LICENSE)，即 `GPL-3.0-only`。第三方代码、二进制文件与素材不因随项目提供而改用本许可。

- **合并许可文本**：主项目（`GPL-3.0-only`）、PlayCover（`GPL-3.0`）、PlayTools / AKInterface（`AGPL-3.0`）、Appleseum（`Apache-2.0` 及其中 Go 派生代码的 `BSD-3-Clause`）以及 unfairplay、ipatool（均为 `MIT`）的完整许可文本已统一收录在根目录 [LICENSE](LICENSE) 中。
- **PlayCover**：界面与运行逻辑部分改编自 PlayCover，采用 GPLv3 许可，上游项目：<https://github.com/PlayCover/PlayCover>。
- **PlayTools / AKInterface**：随包修改版按其 GNU AGPLv3 许可提供。上游版本、修改说明及重建方式见 [NOTICE](Sources/mhyPlayCore/Resources/PlayTools/NOTICE)，对应源码见 [Source.tar.gz](Sources/mhyPlayCore/Resources/PlayTools/Source.tar.gz)。
- **Appleseum**：项目包含本地服务及[账号名称相关补丁](Tools/appleseum-account-name.patch)。补丁不等同于完整服务源码，再分发前请另行核实服务及其依赖的许可证和对应源码要求。
- **unfairplay**：<https://github.com/DrWhax/unfairplay>（MIT）。
- **ipatool**：<https://github.com/majd/ipatool>（MIT）。
- **商标与素材**：游戏名称、标志、图标、图片、视频及其他第三方内容的权利归各自权利人所有，本项目不授予这些内容的商标或素材使用权。

本项目仅作为个人学习使用，如有侵权请联系邮箱：sylker@qq.com，我们会及时处理。
