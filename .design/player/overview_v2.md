# v2.0.0 三模式播放器 · 开发完成总览

## 交付内容

按 `DEV_PLAN.md` 的 P0–P7 全部完成，版本 **2.0.0 · 三合一**，已打包发布。

- **音乐模式**：原有界面与交互完全保留（零回归），是三页切换器的 page 0。
- **视频模式**：76px 图标轨道 + 搜索栏 + 16:9 播放舞台 + 右侧剧集队列 + 底部播放条。
- **动漫模式**：232px 追番/搜索栏 + 72px 顶栏 + 番剧横幅 + 3 列分集卡 + 底部播放条。

三个模式各自有模式切换器，切换时整屏替换布局和侧栏；配色沿用四套主题的
同一组令牌（底色 / 墨色 / 朱红 `#F5513A`），未引入第二种强调色。

## 核心实现

| 阶段 | 内容 | 关键文件 |
| --- | --- | --- |
| P1 | schema 4→5，5 张新表，配置键 14→30 | `core/database.py`, `config/settings.py`, `core/media/` |
| P2 | HTTP 会话、SSRF 双层校验、本地 m3u8 重写代理 | `core/net/http.py`, `ssrf.py`, `proxy.py` |
| P3 | Apple CMS 搜索/详情/线路解析、多源并发聚合、健康度 | `core/video/cms.py`, `service.py` |
| P4 | Kazumi 规则（XPath/JSONPath）、分集地址三级解析 | `core/anime/rule.py`, `strategy.py`, `service.py`, `resolver.py` |
| P5 | QWebEngine + 本地 hls.js，QWebChannel 双向桥，JS hook 兜底 | `ui/player/`, `assets/js/` |
| P6 | 三模式整屏切换、音乐零回归、主题令牌扩展 | `ui/main_window.py`, `views/`, `mode_switch.py`, `player_bar.py` |
| P7 | 源/规则/播放设置、测试、发版 | `ui/media_settings.py`, `tests/`, `version.py` |

## 验证结果

- 5 组自动化测试全通过：schema 增量升级、代理 m3u8 重写与 SSRF、视频多源并发与超时隔离、动漫规则解析、三模式切换与音乐零回归。
- 编译、冒烟、offscreen 截图均正常：`mode-music.png` / `mode-video.png` / `mode-anime.png`。
- 打包自检 `--check` 返回 `local: 2.2.0`；主程序 `--launch` 持续运行。
- 全包含 QtWebEngine、lxml、Node 运行时；精简包含全部新增业务模块与 hls.js。
- Release：https://github.com/antianxu14951/TTPlayer/releases/tag/v2.2.0

## v2.1.0 热修（2026-11-29）

- 症状：播放音乐时程序异常退出，退出码 `0xC0000005`，日志出现 `Could not convert argument QJsonValue(null) to target type PySide::PyObjectWrapper`。
- 根因：WebChannel 桥 `PlayerBridge.onEvent` 声明为 `@Slot(str, object)`；JS 层把 `null`（以及未就绪时长的 `NaN`）序列化进 QWebChannel，PySide6 无法把 `QJsonValue(null)` 转成 `PyObjectWrapper`，触发段错误。
- 修复：`assets/js/player.js` 的 `emit()` 统一把 `null` / `undefined` / 非有限数归一化为空字符串；Python 槽参数由 `object` 收窄为 `str`，切断 `PyObjectWrapper` 转换路径。
- 验证：最小复现脚本修复前 `exit=139`、修复后 `exit=0`；新增 `tests/test_webchannel_null.py`；三模式冒烟、5 组测试、全量编译均通过。
- 发版：按重大 bug 修复规则升次版本 `2.0.0 → 2.1.0`，已打包并发布 Release。

## 已知边界

- QWebEngine 使安装包明显变大（全包 326MB）；这是 HLS 播放与规则兜底能力的代价。
- 不内置任何资源站或番剧规则；源由用户自行添加，不提供绕过 DRM 的能力。
- offscreen 测试环境下 WebEngine 舞台显示白色，属测试环境限制，真实 GUI 正常。

## 分支与版本

- `develop` 开发并提交 → `master` 快进合并 → 推送远程 → 发 Release。
- 版本号按项目规则：大版本升级 `2.0.0`（主版本 +1，其余归零）。

## v2.2.0 界面精简：搜索优先

- 默认态：视频 / 动漫进入后只有顶栏搜索框与居中引导，移除空播放器舞台、空队列、空播放条、无功能图标轨道与大红横幅。
- 观看态：搜索结果单击选片后才出现播放器、剧集列表 / 分集卡片与播放条，顶栏出现「← 返回搜索」。
- 后台多源结果陆续返回时只更新结果列表，不再把用户从观看态踢回搜索页。
- 保持 MainWindow 依赖的公共 API 不变；音乐模式零回归。
- 验证：新增 `tests/test_search_watch.py`，7 组测试全通过；四主题 QSS 渲染正常。
- 截图：`mode-video.png` / `mode-anime.png`（搜索态），`mode-video-watch.png` / `mode-anime-watch.png`（观看态）。
