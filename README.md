# TT播放器 — Flutter 重构版

TT播放器的 Flutter 全新重构版（v3.0.0），三模式桌面媒体播放器：**音乐 / 视频 / 动漫**。
根目录 `update.py` 与 `version.py` 保留不动，作为后续更新引导与版本管理入口；
`core/js/lx_host.js` 音源沙箱宿主继续复用。

## 快速开始

```bash
flutter pub get
flutter run -d windows
# 或直接双击 快速启动.bat
```

要求：Flutter 3.x stable（开发时使用 3.50.1 / Dart 3.14）、Windows 10+。

## 首次构建系统准备（一次性）

`flutter build windows` 需要两项系统级准备：

1. **开启 Windows 开发人员模式**（插件需要符号链接权限）：
   设置 → 系统 → 开发人员选项 → 开发人员模式；
   或运行 `start ms-settings:developers`。
2. **安装 Visual Studio 2022 Build Tools（含 C++ 工作负载）**：

```powershell
winget install Microsoft.VisualStudio.2022.BuildTools --override "--quiet --wait --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"
```

之后运行 `flutter doctor` 确认 Visual Studio 一项打勾。

## 构建发布包

```bash
快速打包.bat
```

脚本会执行 `flutter build windows --release`，把产物复制到 `dist\TT播放器\`（入口 exe 重命名为 TT播放器.exe），然后附带 `sources/`（音源/视频源/番剧规则脚本）、`runtime/`（Node 运行时）与 `core/js/`（lx_host.js 宿主），产出可直接分发的完整包。

## 架构

```
lib/
├── main.dart              # 入口：窗口/数据库/本地代理/LX 引导
├── core/
│   ├── theme/             # 四套色板 + Material 3 主题（朱红点缀 #F5513A）
│   ├── models/            # Track / MediaItem / AnimeRule 等
│   ├── db/                # SQLite schema v5，与旧版共用数据目录
│   ├── net/               # Dio + SSRF 校验 + 本地代理（UA/Referer/m3u8 重写）
│   ├── music/             # media_kit 播放、曲库、LX 音源 Node 桥接
│   ├── video/             # Apple CMS V10 解析、聚合分组、源订阅与健康度
│   ├── anime/             # Kazumi 规则引擎（迷你 XPath / JSONPath）、Bangumi 日历
│   └── update/            # GitHub Release 更新检查
├── ui/                    # shell / music / video / anime / settings + common
└──（目录命名与旧 Python 版 core/、ui/ 结构对应）
```

## 关键技术决策

| 领域 | 方案 |
| --- | --- |
| 播放内核 | media_kit（libmpv），H.264/AAC/HLS/AES-128 全支持 |
| 播放鉴权 | 本地 HTTP 代理补 UA/Referer 并重写 m3u8 清单 |
| 状态管理 | Riverpod 2.x（Notifier / AsyncNotifier） |
| 数据库 | sqflite_common_ffi，schema v5 与 Python 版完全同构，共用 `%APPDATA%/MusicPlayer` |
| LX 音源 | dart:io Process 启动 Node，stdin/stdout JSON 行协议，复用 `core/js/lx_host.js` |
| 规则解析 | 自实现迷你 XPath / JSONPath（xml 包） |

## 测试

```bash
flutter test        # 核心解析逻辑单测（更新比较/CMS/分集/聚合/JSONPath）
flutter analyze
```
