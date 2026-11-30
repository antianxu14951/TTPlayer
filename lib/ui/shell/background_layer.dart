/// 全窗背景层 —— 对应 Python 版 ui/background.py。
///
/// 覆盖整个窗口的装饰层，固定 20% 不透明度（旧版已删除用户自定义）；
/// 图片按原始像素 1:1 居中绘制、超窗部分裁剪，绝不缩放拉伸；
/// 视频用 media_kit 无限循环静音播放，仅取画面作壁纸。
/// IgnorePointer 让鼠标事件全部穿透到下层 UI。
library;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/db/settings_store.dart';

const double kBackgroundOpacity = 0.20;

const _videoExtensions = {'.mp4', '.m4v', '.avi', '.mov', '.mkv', '.webm'};

class BackgroundLayer extends ConsumerStatefulWidget {
  const BackgroundLayer({super.key});

  @override
  ConsumerState<BackgroundLayer> createState() => _BackgroundLayerState();
}

class _BackgroundLayerState extends ConsumerState<BackgroundLayer> {
  Player? _videoPlayer;
  VideoController? _videoController;
  String? _playingVideoPath;

  bool _isVideo(String path) {
    final ext = path.substring(path.lastIndexOf('.')).toLowerCase();
    return _videoExtensions.contains(ext);
  }

  void _ensureVideoPlayer(String path) {
    if (_playingVideoPath == path && _videoPlayer != null) return;
    _teardownVideo();
    final player = Player(configuration: const PlayerConfiguration(muted: true));
    player.setPlaylistMode(PlaylistMode.loop);
    player.setVolume(0);
    player.open(Media(path));
    _videoPlayer = player;
    _videoController = VideoController(player);
    _playingVideoPath = path;
  }

  void _teardownVideo() {
    _videoPlayer?.dispose();
    _videoPlayer = null;
    _videoController = null;
    _playingVideoPath = null;
  }

  @override
  void dispose() {
    _teardownVideo();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bgPath = ref.watch(
          settingsProvider.select((s) => s.value?.backgroundPath ?? ''),
        );
    if (bgPath.isEmpty || !File(bgPath).existsSync()) {
      return const SizedBox.shrink();
    }

    if (_isVideo(bgPath)) {
      _ensureVideoPlayer(bgPath);
      final controller = _videoController;
      if (controller == null) return const SizedBox.shrink();
      return IgnorePointer(
        child: Opacity(
          opacity: kBackgroundOpacity,
          child: ClipRect(
            child: Video(
              controller: controller,
              fit: BoxFit.none,
              controls: NoVideoControls,
            ),
          ),
        ),
      );
    }

    // 图片：原始像素 1:1 居中绘制，超窗裁剪，不缩放不拉伸。
    return IgnorePointer(
      child: Opacity(
        opacity: kBackgroundOpacity,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.center,
            maxWidth: double.infinity,
            maxHeight: double.infinity,
            child: Image.file(File(bgPath), fit: BoxFit.none),
          ),
        ),
      ),
    );
  }
}
