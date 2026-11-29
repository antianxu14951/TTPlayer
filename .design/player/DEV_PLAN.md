# TT播放器 三模式升级 · 详细开发计划

> 状态：**P0–P7 全部完成，v2.0.0 已打包发布**（2026-11-29）
> 目标：在一个 1120×760 的 PySide6 窗口内实现音乐 / 视频 / 动漫三种模式，切换时整套布局重构（见 `.design/player/` 高保真原型）。
> 参考项目：`LibreSpark/LibreTV`（视频聚合）、`Predidit/Kazumi`（规则化番剧采集）。

---

## 一、调研结论

### 1. LibreTV：视频源解析、搜索、播放

**源模型**：用户添加 Apple CMS（苹果 CMS V10）采集站接口，例如 `https://example.com/api.php/provide/vod`。源订阅格式支持插件自定义 JSON、TVBOX 配置中的 `sites`（`type:1`）、接口目录 `baseUrl`；不内置任何源。

**搜索链路**：
- `POST /api/search`，入参 `wd` + `sources[]` + `filterAdult`。
- 每个源请求 `${base}?ac=videolist&wd=${wd}&pg=${page}`，先取第 1 页读 `pagecount`，实际页数 = `min(pagecount, SEARCH_MAX_PAGES)`（默认 5，上限 50），后续页并行抓取。
- 单源总死线默认 10s；每页超时 8s；源级失败不影响整体；服务端聚合 60 秒短缓存；支持 NDJSON 流式逐源返回。
- 结果映射：`vod_id / vod_name / vod_pic / type_name / vod_year / vod_area / vod_remarks`。
- 去重键 `sourceKey_vodId`；再做成人关键词过滤 + 标题相关性过滤（去标点、分词、季数别名）+ 精确命中优先排序。

**详情 / 分集链路**：
- `GET /api/detail?id=...&source=...`，请求 `${base}?ac=videolist&ids=${id}`。
- 分集字段 `vod_play_url` 格式为 `线路1$$$线路2`，线路内为 `集名$URL#集名$URL`；**优先选择含 `.m3u8` 的线路**，否则回退第一条。
- 列表接口拿不到播放地址时，降级爬详情页 `${detailRoot}/index.php/vod/detail/id/${id}.html`，用正则提取 `$https://...m3u8` 和特殊日期哈希路径。

**播放链路**：
- 播放内核 ArtPlayer + hls.js；播放页 `/watch/:source/:id/:index`。
- 通用代理 `/api/proxy?url=<encoded>`：SSRF 校验（协议白名单 + DNS 解析后内网拦截）、UA/Range 转发、安全重定向、流式透传；**m3u8 文本会被重写**，把分片、key、map 地址改成本站代理地址，解决 CORS 与防盗链。
- 直播另有长连接代理（只对响应头设超时，body 无限流式透传），点播不需要。
- 播放器功能：广告分片过滤、片头/中段/片尾跳过标记、换源测速、倍速、快捷键、自动连播、IndexedDB 精确续播、本集下载。

### 2. Kazumi：规则化番剧采集、搜索、播放

**源模型**：规则 JSON（`Predidit/KazumiRules`），一条规则一个站点，形如：

```json
{
  "api": "2", "type": "anime", "name": "233dm", "version": "1.0",
  "muliSources": true, "useWebview": true, "useNativePlayer": true,
  "usePost": false, "baseURL": "https://www.233dm.cc",
  "searchURL": "https://www.233dm.cc/vs.html?wd=@keyword",
  "searchList": "//div[@class='movie-ul']/div",
  "searchName": "//div[@class='title']",
  "searchResult": "//a",
  "chapterRoads": "//div[@class='tab-content']/div",
  "chapterResult": "//a"
}
```

核心是五条 XPath：`searchList` → 结果节点集合，节点内再取 `searchName`（名称）与 `searchResult`（`href`）；详情 Page 内 `chapterRoads` → 线路节点集合，线路内 `chapterResult` → 每集 `<a href>`，相对地址用 `baseURL` 归一化。规则支持 `@keyword` / `@source` 占位符、POST 表单、Referer、UA、反爬验证码配置；API Level 5 支持 HLS 广告过滤。

新版还支持 `searchMode/chapterMode = "api"` 的 JSONPath 规则：`request{method,url,headers,query,bodyType,body}` + `listPath/namePath/sourcePath/sourceTemplate`，分集支持 `nested`（`roadsPath/episodesPath/episodeUrlPath`）与 `delimited`（`$$$` 线路、`#` 集、`$` 字段）两种格式，另有 `variables` + `episodePage` 模板拼最终播放页。

**搜索链路**：每条启用规则并发执行 `RuleEngine.search(keyword)` → 准备请求（替换 `@keyword`，GET 或 POST form）→ 抓 HTML/JSON → 按 mode 分派 XPath/JSONPath 策略 → 产出 `PluginSearchResponse{pluginName, data:[{name, src}]}`；失败分类为验证码 / 无结果 / 网络错误，规则有效性跟踪。

**播放地址解析（关键差异）**：Kazumi 的规则只解析到**分集网页 URL**，不是直接媒体地址。真正地址由 `IVideoSourceService.resolve(episodeUrl)` 获取：
- 常规模式：无头 WebView 注入 JS，hook `Response.prototype.text`（检查文本是否以 `#EXTM3U` 开头）、hook `XMLHttpRequest.prototype.open`（`load` 后检查 `responseText`）、`MutationObserver` + 1 秒轮询扫描 `<video src>` / `<source src>`，注入 iframe 内同类 hook；候选地址经 JS Bridge 回传 Dart。
- legacy 模式：扫描 iframe `src` 回传，Dart 侧 `decodeVideoSource()` 解码成真实地址。
- 原生兜底：`shouldInterceptRequest` 拦截 `.m3u8` 或带 `Range: bytes=` 的视频请求，并过滤广告域名。

**元数据与弹幕**：Bangumi 开放 API 提供番剧元数据 / 放送表；弹弹play 提供弹幕；播放器基于 media-kit。

### 3. 两个项目的取舍

| 能力 | LibreTV | Kazumi | 我们采用 |
| --- | --- | --- | --- |
| 视频源 | 固定 CMS API，字段统一 | 无（面向番剧） | 视频用 CMS API |
| 搜索 | 服务端多源聚合、分页、健康度 | 每规则并发 XPath/JSONPath | 两者都实现，统一结果模型 |
| 详情页 | JSON 优先 + HTML 兜底 | 规则 XPath/JSONPath | 视频用前者，动漫用后者 |
| 播放地址 | 详情接口直接给 m3u8 | WebView 运行时拦截 | 直给优先；拦截作为兜底 |
| 播放内核 | hls.js + ArtPlayer | media-kit + WebView hook | QWebEngine + hls.js |

---

## 二、架构决策

1. **保持引导器架构**：exe 仍是 `update.py`，业务源码在 `_internal/app/`，升级只替换业务目录。所有新增模块放在 `core/` 与 `ui/` 子目录，根目录文件不增加。
2. **播放器内核选 QWebEngineView + 本地 hls.js**：
   - 环境已具备 `PySide6.QtWebEngineWidgets` / `QtWebChannel` / `QtMultimedia`（6.12.0）。
   - hls.js 与 LibreTV 同源，可直接复用广告分片过滤、倍速、画质、全屏；同一 WebEngine 还能承载 Kazumi 式 JS hook，作为播放地址兜底解析器。
   - 代价：打包体积明显增加，PyInstaller 需显式收集 WebEngine 资源；这是为"真正能播 HLS"付的必要成本。
   - `QMediaPlayer` 留作 direct MP4 的轻量后备，不作为主方案。
3. **Python 负责全部业务**：源管理、请求/解析、聚合、缓存、健康度、进度持久化、布局与交互全部 Python；Web 层只承担解码与播放，不放业务逻辑。
4. **布局重构落地方式**：`MainWindow` 退化为薄壳，持有侧栏容器、顶栏容器、主区 `QStackedWidget`、统一播放条；三个模式各自是一组 Page + 侧栏部件，切换时移除旧布局、装入新布局并替换播放条右侧功能槽。不是共用一张固定表格换数据。
5. **不内置任何资源站/番剧源规则**：只提供解析能力与用户自助添加/订阅；不绕过 DRM，不内置破解逻辑。

---

## 三、目录规划（根目录文件保持不变）

```
config/
  settings.py          # 新增模式与播放器配置键
core/
  database.py          # SCHEMA_VERSION 4 -> 5，新增 5 张表
  media/
    models.py          # 统一媒体模型：MediaKind / MediaItem / Episode / Progress
    health.py          # 源健康度阶梯停用与恢复
  net/
    http.py            # 统一 Session、UA、超时、重试、安全重定向
    ssrf.py            # 目标地址与 DNS 解析后的私网拦截
    proxy.py           # 本地 127.0.0.1 代理：m3u8 重写 + 分片/key 透传
  video/
    cms.py             # Apple CMS 解析（搜索 / 详情 / 分集 / 相关性与成人过滤）
    service.py         # 多源并发搜索、分页、聚合、缓存、信号回调
  anime/
    rule.py            # 规则模型 + XPath / JSONPath 两种策略
    service.py         # 规则并发搜索、章节解析、规则导入导出、Bangumi 元数据
    resolver.py        # 分集页 -> 真实媒体地址（Python 优先，WebEngine 兜底）
ui/
  main_window.py       # 薄壳：侧栏 / 顶栏 / 主区 / 播放条四槽
  mode_switch.py       # 应用级三模式切换组件
  player_bar.py        # 三模式共用播放条 + 右侧功能槽替换
  player/
    hls_player.py      # QWebEngineView + hls.js + QWebChannel 桥
    resolver_page.py   # 隐藏 WebEngine 页面，复刻 Kazumi 的 JS hook
  views/
    music_view.py      # 迁移现有表格与搜索页，行为不变
    video_view.py      # 76px 图标轨道 + 舞台 + 右侧队列
    anime_view.py      # 232px 追番日历 + 横幅 + 3 列分集卡
  dialogs.py           # 新增视频源 / 番剧规则 / 播放设置页
assets/js/
  player.html          # 本地播放器壳
  hls.min.js           # 本地内置，离线可用（MIT）
  player.css
tests/
  test_cms_parser.py / test_anime_rule.py / test_proxy.py / test_schema.py
```

---

## 四、分阶段任务与验收标准

### P0 · 基线保护与分支（不改功能）
- 从 `master` 切出 `develop`；跑通现有 offscreen 冒烟与编译，记录音乐模式截图作为回归基线。
- 验收：现有功能零回归；根目录文件清单不变。

### P1 · 统一数据模型与持久化
- 新增 `core/media/models.py`；`core/database.py` 升到 schema 5，采用现有 `CREATE TABLE IF NOT EXISTS` + `ALTER TABLE ADD COLUMN` 增量升级方式，不动旧数据。
- 新表：`video_sources(id, name, url, detail, enabled, is_adult, health, disabled_until, created_at)`；`anime_rules(id, name, payload, enabled, origin, version, updated_at)`；`media_progress(kind, media_id, episode_id, position_ms, duration_ms, status, updated_at)`；`media_favorites(kind, media_id, title, cover, payload, created_at)`；`search_history(kind, keyword, searched_at)`。
- `config/settings.py` 新增键：`active_mode`、`video_search_max_pages`、`video_source_timeout_ms`、`video_filter_adult`、`anime_rule_auto_update`、`player_speed`、`player_autoplay`、`player_danmaku`、`player_ad_filter`、`proxy_enabled`。
- 验收：老库自动升级后 20 个原有设置键与歌单/曲目全部保留；新增表可读写。

### P2 · 网络基座与安全
- `core/net/http.py` 统一 Session（Chrome UA、可配超时、重试、安全重定向转发 Range/Referer）。
- `core/net/ssrf.py` 校验协议 http(s)、解析 DNS 后拒绝私网/回环/保留地址（本地代理自身除外）。
- `core/net/proxy.py` 起 `127.0.0.1` 随机端口 HTTP 服务：`/proxy?url=` 转发；m3u8 响应以重定向后最终 URL 为 base 重写分片/key/map 为本地代理地址；其余流式透传并转发 Range 与缓存头。
- 验收：用本地假服务器测试分页请求、m3u8 相对地址重写、私网地址被拒、Range 透传。

### P3 · 视频模块（LibreTV 复刻）
- `core/video/cms.py`：`parse_search_list` / `parse_detail` / `extract_episodes_from_play_url`（优先 m3u8 线路）/ `extract_m3u8_from_text` / `parse_detail_page_html` / 成人关键词过滤 / `normalize_title` + 相关性过滤。
- `core/video/service.py`：多源 `ThreadPoolExecutor` 并发；首页读 `pagecount`，后续页并发；单源总死线；结果去重、过滤、精确命中排序；60 秒缓存；通过 Qt Signal 逐源回调，UI 可先出结果。
- `core/media/health.py`：连续失败阶梯停用 30 分钟 → 24 小时 → 长期，可手动恢复。
- 验收：录制的假响应 Fixture 覆盖"无 m3u8 线路回退""`list: null`""详情页 HTML 兜底""跨源同名聚合"；单源超时不影响其余源。

### P4 · 动漫模块（Kazumi 复刻）
- `core/anime/rule.py`：规则 dataclass，兼容 api 1–9；XPath 五选择器 + `@keyword` / `@source` 替换、相对 URL 归一化、POST form；JSONPath 模式支持 `searchApiConfig` / `chapterApiConfig`，nested 与 `$$$`/`#`/`$` delimited 两种分集格式；Referer / UA / 验证码配置字段保留。
- `core/anime/service.py`：规则并发搜索与章节解析、失败分类、规则有效性跟踪；规则 JSON 导入/导出/订阅（只接受用户指定 URL）；Bangumi API 拉取放送日历与番剧元数据，缓存落 SQLite。
- `core/anime/resolver.py`：先用 Python 抓分集页，正则提取 `#EXTM3U`、直接 m3u8/mp4、常见播放器配置与 iframe src；失败时启用隐藏 WebEngine 页，注入 Kazumi 同款 hook（`Response.prototype.text`、`XHR.open`、`video/source src`、`MutationObserver`、iframe 注入），经 QWebChannel 回传候选地址；广告域名过滤。
- 验收：用本地假页面验证五选择器解析、JSONPath 两种格式、相对地址拼接、直链优先 / hook 兜底路径。

### P5 · 播放内核与桥接
- `ui/player/hls_player.py`：QWebEngineView 加载 `assets/js/player.html`，内置 hls.js；QWebChannel 暴露 `load(url, headers)` / `play` / `pause` / `seek` / `setRate` / `setFullscreen` / `setAdFilter`，回传 `positionChanged` / `durationChanged` / `stateChanged` / `error`。所有媒体请求走 P2 本地代理。
- `ui/player/resolver_page.py`：隐藏 WebEngine 页面，仅用于 P4 的地址解析兜底，解析完立即卸载。
- 验收：本地测试流可播放、拖动、倍速、全屏；m3u8 分片全部经代理；页面关闭无残留进程。

### P6 · UI 三模式重构（对照高保真原型）
- `ui/mode_switch.py` 放在顶栏固定位置，三个模式共用同一组件。
- `ui/views/music_view.py`：把现有表格、搜索页、歌单列表整体迁移，保持原有交互与设置不变。
- `ui/views/video_view.py`：76px 图标轨道、60px 顶栏、720×405 舞台、右侧剧集队列；搜索走 P3。
- `ui/views/anime_view.py`：232px 追番日历 + 列表、72px 顶栏、横幅 + 3 列分集卡；搜索走 P4。
- `ui/player_bar.py`：统一播放条，只替换右侧功能槽（音乐：音量/播放模式/设备/队列；视频：倍速/全屏/画中画；动漫：已看/自动连播/弹幕）。
- `ui/main_window.py` 改为四槽壳，切换时重建侧栏与主区；`ui/theme.py` 补新控件选择器；`ui/themes.py` 不新增强调色。
- 验收：三模式截图与 `.design/player/*.svg` 对齐；音乐模式功能与 P0 基线一致；切换不残留旧控件、不泄漏信号。

### P7 · 设置、体验、测试与发布
- `ui/dialogs.py`：视频源管理（增删改、探活、订阅、导入导出）、番剧规则管理（增删改、导入导出、订阅、测试）、播放设置（倍速、自动连播、弹幕、广告过滤、缓存目录）。
- 统一续播：音乐沿用 `playback_state`，视频/动漫写 `media_progress`；收藏写 `media_favorites`。
- 全量测试：offscreen 启动、三模式切换、断网/坏源降级、数据库从旧版升级、打包后启动。
- 文档只更新 `docs/`；版本号按项目规则升 `2.0.0`（大版本升级），`develop` 验证后合并 `master`，改 `version.py`，重新打包并用 `tools/release.py` 发 Release。
- 验收：精简包与全包都能启动三模式；Release Notes 由 `version.py` 的 `RELEASES` 生成；根目录仍只有约定的 7 个文件。

---

## 五、依赖与打包影响

- `requirements.txt` 新增：`lxml>=5.0`（XPath）、`jsonpath-ng>=1.6`（JSONPath，当前环境已具备但需显式声明）。
- `assets/js/hls.min.js` 本地内置，不依赖 CDN；许可证随包保留。
- `TT播放器.spec`：`RUNTIME_HIDDEN_IMPORTS` 增加 `PySide6.QtWebEngineWidgets` / `QtWebChannel` / `QtWebCore` / `lxml.etree` / `jsonpath_ng`；`APP_DATAS` 增加 `assets/js/*` 到 `app/assets/js`（随精简包升级）；`BUSINESS_EXCLUDES` 补齐新模块名。
- 打包体积会因 WebEngine 明显增大；需在发版前实测安装包大小并评估是否拆成可选组件。若体积不可接受，降级方案是把 WebEngine 改为外置可选插件，视频仅支持直链 MP4/浏览器调用——但这会损失 HLS 与规则兜底能力，需单独确认。

---

## 六、风险与边界

1. **源可用性**：采集站与番剧站随时改版或失效，解析必须做失败隔离、健康度停用与清晰的错误提示，不承诺特定站点永久可用。
2. **播放地址解析**：Kazumi 的 WebView hook 依赖页面脚本行为，跨域 iframe 与动态混淆会失效；采用"直链优先 + hook 兜底 + 明确报错"三级策略。
3. **HLS 广告过滤**：基于分片特征/时长的启发式，可能误伤；默认关闭，用户可开。
4. **体积与兼容**：WebEngine 在 PyInstaller onedir 下需实测；Windows 7 等老系统不支持，需在项目支持范围内验证。
5. **合规**：不内置任何站点、不提供绕过付费/DRM 的能力；只解析用户自行添加的公开接口，保留免责声明。
6. **音乐零回归**：P6 先迁移再改造，每阶段用 P0 基线截图与冒烟脚本比对。

---

## 七、需要你确认的一个取舍

采用 **QWebEngineView + hls.js** 作为视频/动漫播放内核：功能最完整、与两个参考项目最接近，但打包体积会明显变大。若你更看重体积，可在 P0 后改为"直链播放 + 外部播放器"的轻量方案，但会失去 HLS 广告过滤、倍速/画质控制和规则兜底解析。

**当前状态：计划完成，未修改任何代码。确认后从 P0 开始逐阶段执行。**
