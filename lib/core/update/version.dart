/// 版本单一事实源 —— 对应旧 Python 版 `version.py`。
///
/// 【为什么还需要一份 Dart 常量】
/// 构建系统只认 `pubspec.yaml` 里的 `version:`，但运行时要显示版本、更新
/// 检查要比对版本、更新日志要按最近在前排列。如果 UI 里各写各的字符串，
/// 迟早出现"设置页写 3.0.0、更新日志最新是 2.3.0"的漂移。
///
/// 所以约定：**`kAppVersion` 与 `pubspec.yaml` 的 version 必须一致**，
/// 由 `test/version_test.dart` 直接读 pubspec 断言，漂移会立刻红。
/// 发版时不要手改这两个地方，跑 `dart run tool/bump.dart <patch|minor|major>`
/// 一次改完（pubspec + 本文件 + 发布记录）。
///
/// 旧 `update.py` 引导器已删除：Flutter 产物是 AOT 编译的整体，
/// 不存在"只替换 _internal/app 源码目录"的热更结构，更新逻辑改由
/// `lib/core/update/update_service.dart` 走整包替换。
library;

/// 当前版本（语义化版本，不含 build number）。
const String kAppVersion = '3.1.0';

/// 代号，随大版本走。
const String kAppCodename = '三合一';

/// ISO 8601 发布日。
const String kReleaseDate = '2026-12-02';

/// `v3.0.0`
const String kAppVersionString = 'v$kAppVersion';

/// `v3.0.0 · 三合一`
String displayAppVersion() => '$kAppVersionString · $kAppCodename';

/// 解析 `3.1.2` / `v3.1.2` / `3.1.2-beta.1` 为 `(3, 1, 2)`；无法解析返回 null。
///
/// 不锚定结尾：GitHub 上打 `v3.1.0-rc1` 这种 tag 很常见，锚死会让整个更新
/// 检查静默失效（这正是旧 Python 版 `^v?(\d+)\.(\d+)\.(\d+)$` 的坑）。
(int, int, int)? parseAppVersion(String text) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)').firstMatch(text.trim());
  if (m == null) return null;
  final major = int.tryParse(m.group(1)!);
  final minor = int.tryParse(m.group(2)!);
  final patch = int.tryParse(m.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  return (major, minor, patch);
}

/// [candidate] 是否比 [than] 新。任一方解析失败一律视为"不更新"，
/// 避免脏数据触发误升级。
bool isNewerVersion(String candidate, {String than = kAppVersion}) {
  final a = parseAppVersion(candidate);
  final b = parseAppVersion(than);
  if (a == null || b == null) return false;
  if (a.$1 != b.$1) return a.$1 > b.$1;
  if (a.$2 != b.$2) return a.$2 > b.$2;
  return a.$3 > b.$3;
}

/// 一条发布记录。
class AppRelease {
  const AppRelease({
    required this.version,
    required this.codename,
    required this.date,
    required this.notes,
  });

  final String version;
  final String codename;
  final String date;
  final List<String> notes;

  String get title => 'v$version';
}

/// 发布历史，**最新在前**。
///
/// 新增条目的位置由 `// bump:insert` 标记决定 —— `tool/bump.dart` 会把新条目
/// 插在这行之后，别删这行注释。
const List<AppRelease> kReleases = <AppRelease>[
  // bump:insert
  AppRelease(
    version: '3.1.0',
    codename: kAppCodename,
    date: '2026-12-02',
    notes: [
      '新增搜索历史（动漫/视频/音乐统一下拉交互）；动漫封面新增 Kitsu 兜底通道；动漫搜索结果改为封面卡片网格',
    ],
  ),

  AppRelease(
    version: '3.0.1',
    codename: kAppCodename,
    date: '2026-12-02',
    notes: [
      '修复播放全屏：全屏时隐藏顶栏与底栏；全屏状态下直接返回不再把返回页撑满屏；点击全屏不再意外退出播放页',
    ],
  ),

  AppRelease(
    version: '3.0.0',
    codename: kAppCodename,
    date: kReleaseDate,
    notes: [
      '由 PySide6 重写为 Flutter：音乐 / 视频 / 动漫仍在同一窗口切换，冷启动明显更快',
      '播放内核换成 libmpv（media_kit），H.264 / AAC / HLS / AES-128 加密流直接解码，'
          '不再受 QtWebEngine 开源编解码器限制',
      '动漫接入 Kazumi 规则引擎与 WebView2 原生嗅探双通道，实测 13 个命中站里 7 个可播',
      '移除「播放源」面板：候选线路直接在主播放器上试开，播上即收工，失败自动换站',
      '播放界面补齐全屏入口（Esc 先退全屏、再关选集），离开播放页自动恢复窗口模式',
      '动漫规则支持在线增量更新，启动时按 6 小时节流自动检查，站点换域名不用等新版本',
      '自动更新改为应用内完成：检查 GitHub Release、下载整包、退出后替换并重启',
    ],
  ),
  AppRelease(
    version: '2.3.0',
    codename: '三合一',
    date: '2026-11-30',
    notes: [
      '修复视频与动漫始终黑屏无法播放：播放内核由 QWebEngineView + hls.js 换成 QMediaPlayer',
      '根因是 PySide6 自带的 QtWebEngine 为开源编解码器构建，不支持 H.264/AAC，'
          'hls.js 拿到分片后在创建 SourceBuffer 时即致命失败，JS 层无法绕过',
      '新内核走 QtMultimedia 的 FFmpeg 后端，H.264 / AAC / HLS / AES-128 加密流均可直接解码',
      '播放改为经本地代理转发，由代理补齐采集站校验的 User-Agent 与 Referer',
      '移除 assets/js 下的播放器页面与内置 hls.js，安装包体积相应减小',
    ],
  ),
  AppRelease(
    version: '2.1.0',
    codename: '三合一',
    date: '2026-11-29',
    notes: [
      '修复切换/启动视频与动漫模式时，播放桥收到空参数导致程序异常退出的问题',
      '播放器与网页桥接的通信参数统一为字符串，杜绝空值触发 Qt 元对象转换崩溃',
    ],
  ),
  AppRelease(
    version: '2.0.0',
    codename: '三合一',
    date: '2026-11-29',
    notes: [
      '三模式播放器：音乐 / 视频 / 动漫在同一窗口内切换，侧栏、顶栏与主区布局随模式重构',
      '视频模式：Apple CMS 多源并发搜索、分页聚合、健康度停用、m3u8 优先线路与详情页兜底',
      '动漫模式：Kazumi 规则（XPath / JSONPath）解析、分集地址三层解析、Bangumi 放送日历',
      '内置本地代理与 hls.js：HLS 播放、倍速、全屏、画中画、广告过滤与跨域资源透传',
      '新增视频源 / 番剧规则 / 播放设置页面；原有音乐功能零回归',
    ],
  ),
  AppRelease(
    version: '1.3.1',
    codename: '晨光',
    date: '2026-11-29',
    notes: [
      '移除桌面宠物挂件：相关源码、动画素材与设置项一并删除，安装包体积更小',
      '清理旧版本残留的宠物配置，升级后不再读取孤儿设置项',
      '播放器、音源、主题与曲库功能保持不变',
    ],
  ),
  AppRelease(
    version: '1.3.0',
    codename: '三合一',
    date: '2026-11-29',
    notes: [
      '修复音源加载：全包内置 Node.js 运行时，其他电脑打开不再提示「没有可用音源」',
      'FFmpeg 改为使用程序内置的 runtime/ffmpeg，设置中不再需要手动指定路径',
      '暂不开放桌面宠物挂件，设置中相关选项已隐藏',
    ],
  ),
  AppRelease(
    version: '1.2.0',
    codename: '三合一',
    date: '2026-11-28',
    notes: [
      '长歌名跑马灯：播放器与正在播放歌单里，歌名超出宽度时自动循环滚动，不再被省略号截断',
      '正在播放歌单加宽：标题列从 76px 提到 138px，歌手与专辑不再抢走歌名的位置',
    ],
  ),
  AppRelease(
    version: '1.1.0',
    codename: '三合一',
    date: '2026-11-28',
    notes: [
      '曲目溯源：聚合搜索导入记录音频原始下载链接，抖音导入记录分享视频链接，'
          '文件丢失后可凭来源重新获取',
      '数据库自动升级：旧库打开时自动补齐新字段，原有数据不受影响',
      '自动升级通道：程序启动时检查 GitHub Release，发现新版自动下载安装，'
          '无需手动重新下载安装包',
    ],
  ),
  AppRelease(
    version: '1.0.0',
    codename: '三合一',
    date: '2026-11-27',
    notes: [
      '四套可即时切换的主题（暖白晨光 / 墨蓝夜曲 / 奶油胶片 / 薄雾清晨）',
      '无按钮、无系统音效的绿色提醒浮层',
      '主题感知的图标、封面与背景洗白层',
    ],
  ),
];
