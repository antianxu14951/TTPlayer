/// 搜索历史：通用存储（DB 层按 scope 区分模块）+ 下拉面板 UI。
///
/// 交互：聚焦输入框 → 在搜索框正下方弹出覆盖式历史列表（不推挤下方
/// 布局）；失焦 / Esc / 选中词条 / 清空 → 收起。动漫 / 视频 / 音乐共用。
/// 控制器是进程级单例，「记录一次搜索」与「面板显示」共享同一个
/// ValueNotifier，不需要 Riverpod 也不需要手动 setState 同步。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/db/app_database.dart';
import '../../core/theme/app_theme.dart';

/// 每个模块（scope）一份控制器：持有最新历史列表并负责落库。
class SearchHistoryStore {
  SearchHistoryStore._(this.scope);

  final String scope;
  final items = ValueNotifier<List<String>>(const []);
  bool _loaded = false;

  static final Map<String, SearchHistoryStore> _instances =
      <String, SearchHistoryStore>{};

  static SearchHistoryStore of(String scope) => _instances.putIfAbsent(
        scope,
        () => SearchHistoryStore._(scope),
      );

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    items.value = await AppDatabase.instance.searchHistory(scope);
    _loaded = true;
  }

  /// 记录一次搜索并刷新列表（重复关键词刷新时间戳、重新置顶）。
  Future<void> add(String keyword) async {
    await AppDatabase.instance.addSearchHistory(scope, keyword);
    items.value = await AppDatabase.instance.searchHistory(scope);
  }

  Future<void> remove(String keyword) async {
    await AppDatabase.instance.removeSearchHistory(scope, keyword);
    items.value = await AppDatabase.instance.searchHistory(scope);
  }

  Future<void> clear() async {
    await AppDatabase.instance.clearSearchHistory(scope);
    items.value = const [];
  }
}

/// 搜索历史下拉面板：包裹输入框，聚焦时弹出历史列表。
///
/// - 每行：历史图标 + 关键词（点击 = 重搜）+ 删除按钮（只删该条）；
/// - 底部「清除全部」；
/// - 面板宽度跟随输入框，覆盖在下方内容之上；
/// - 收起条件：输入框失焦（点面板外任意处）/ Esc / 选中词条。
class SearchHistoryDropdown extends StatefulWidget {
  const SearchHistoryDropdown({
    super.key,
    required this.scope,
    required this.focusNode,
    required this.child,
    required this.onSearch,
    this.maxShow = 8,
  });

  /// 模块标识（anime / video / music…），与 DB 层 scope 一致。
  final String scope;

  /// 输入框的 FocusNode（调用方创建并挂到输入框上）。
  final FocusNode focusNode;

  /// 被包裹的输入框。
  final Widget child;

  /// 点击历史词条时触发（调用方回填输入框并触发搜索）。
  final ValueChanged<String> onSearch;

  /// 最多展示多少条（存储层默认留 12 条，面板展示更少更清爽）。
  final int maxShow;

  @override
  State<SearchHistoryDropdown> createState() => SearchHistoryDropdownState();
}

class SearchHistoryDropdownState extends State<SearchHistoryDropdown> {
  late final SearchHistoryStore _store = SearchHistoryStore.of(widget.scope);
  final _link = LayerLink();
  final _targetKey = GlobalKey();
  OverlayEntry? _entry;
  double _targetWidth = 320;

  @override
  void initState() {
    super.initState();
    _store.ensureLoaded();
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    _hideOverlay();
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.focusNode.hasFocus) {
      // 等一帧：target 的布局（宽度）就绪后再量尺寸、插面板。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.focusNode.hasFocus) _showOverlay();
      });
    } else {
      _hideOverlay();
    }
  }

  void _showOverlay() {
    if (_entry != null) return;
    final box =
        _targetKey.currentContext?.findRenderObject() as RenderBox?;
    _targetWidth = box?.size.width ?? _targetWidth;
    _entry = OverlayEntry(builder: _buildPanel);
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  void _hideOverlay() {
    _entry?.remove();
    _entry = null;
  }

  Widget _buildPanel(BuildContext context) {
    final c = ttColors(context);
    return Stack(
      children: [
        // 面板外全屏屏障：点任意处 = 输入框失焦 = 面板自动收起。
        // 面板区域命中在 follower 上，不会落到屏障。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.focusNode.unfocus,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          offset: const Offset(0, 4),
          // OverlayEntry 需要 Material 祖先（文字样式/点击效果依赖）。
          child: Material(
            type: MaterialType.transparency,
            child: Container(
              width: _targetWidth,
              constraints: const BoxConstraints(maxHeight: 320),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ValueListenableBuilder<List<String>>(
                valueListenable: _store.items,
                builder: (context, items, _) {
                  final shown = items.take(widget.maxShow).toList();
                  if (shown.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: Text(
                          '暂无搜索历史',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      ),
                    );
                  }
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          shrinkWrap: true,
                          itemCount: shown.length,
                          itemBuilder: (context, i) => _HistoryRow(
                            keyword: shown[i],
                            onPick: () {
                              // 失焦触发面板收起，再交给调用方搜索。
                              widget.focusNode.unfocus();
                              widget.onSearch(shown[i]);
                            },
                            onDelete: () => _store.remove(shown[i]),
                          ),
                        ),
                      ),
                      Divider(height: 1, color: c.border),
                      InkWell(
                        onTap: () {
                          _store.clear();
                          _hideOverlay();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Center(
                            child: Text(
                              '清除全部',
                              style:
                                  TextStyle(fontSize: 12, color: c.muted),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Esc 关面板但不失焦，方便继续输入。
    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            _entry != null) {
          _hideOverlay();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: CompositedTransformTarget(
        link: _link,
        child: KeyedSubtree(key: _targetKey, child: widget.child),
      ),
    );
  }
}

/// 历史行：GestureDetector 而非按钮类组件——点击不请求焦点，
/// 输入框保持聚焦，面板不会因行内点击意外收起。
class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.keyword,
    required this.onPick,
    required this.onDelete,
  });

  final String keyword;
  final VoidCallback onPick;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPick,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.history, size: 14, color: c.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                keyword,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onDelete,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(Icons.close_rounded, size: 14, color: c.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
