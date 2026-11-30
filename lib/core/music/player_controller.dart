/// 音乐播放控制器 —— media_kit 封装，对应 core/player.py。
///
/// 三种循环模式（列表循环/随机/单曲循环），随机模式带已播集合与
/// 历史栈（上一曲按历史回退）；会话持久化（重启恢复歌单+曲目+进度）。
library;
import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import '../db/app_database.dart';
import '../models/track.dart';

enum PlaybackMode { listLoop, shuffle, singleLoop }

PlaybackMode playbackModeFrom(String s) {
  switch (s) {
    case 'shuffle':
      return PlaybackMode.shuffle;
    case 'single_loop':
      return PlaybackMode.singleLoop;
    default:
      return PlaybackMode.listLoop;
  }
}

String playbackModeName(PlaybackMode m) {
  switch (m) {
    case PlaybackMode.shuffle:
      return 'shuffle';
    case PlaybackMode.singleLoop:
      return 'single_loop';
    case PlaybackMode.listLoop:
      return 'list_loop';
  }
}

String playbackModeLabel(PlaybackMode m) {
  switch (m) {
    case PlaybackMode.shuffle:
      return '随机播放';
    case PlaybackMode.singleLoop:
      return '单曲循环';
    case PlaybackMode.listLoop:
      return '列表循环';
  }
}

class PlayerState {
  const PlayerState({
    this.queue = const [],
    this.index = -1,
    this.playing = false,
    this.positionMs = 0,
    this.durationMs = 0,
    this.volume = 0.7,
    this.mode = PlaybackMode.listLoop,
    this.playlistId = 'default',
  });

  final List<Track> queue;
  final int index;
  final bool playing;
  final int positionMs;
  final int durationMs;
  final double volume;
  final PlaybackMode mode;
  final String playlistId;

  Track? get current => (index >= 0 && index < queue.length) ? queue[index] : null;

  PlayerState copyWith({
    List<Track>? queue,
    int? index,
    bool? playing,
    int? positionMs,
    int? durationMs,
    double? volume,
    PlaybackMode? mode,
    String? playlistId,
  }) {
    return PlayerState(
      queue: queue ?? this.queue,
      index: index ?? this.index,
      playing: playing ?? this.playing,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      volume: volume ?? this.volume,
      mode: mode ?? this.mode,
      playlistId: playlistId ?? this.playlistId,
    );
  }
}

class PlayerController extends Notifier<PlayerState> {
  Player? _player;
  final Set<int> _playedCycle = {};
  final List<int> _history = [];
  Timer? _saveTimer;

  @override
  PlayerState build() {
    _initPlayer();
    return const PlayerState(volume: 0.7);
  }

  void _initPlayer() {
    _player = Player();
    _player!.stream.playing.listen((playing) {
      state = state.copyWith(playing: playing);
    });
    _player!.stream.position.listen((pos) {
      state = state.copyWith(positionMs: pos.inMilliseconds);
      _scheduleSave();
    });
    _player!.stream.duration.listen((d) {
      state = state.copyWith(durationMs: d.inMilliseconds);
    });
    _player!.stream.completed.listen((completed) {
      if (completed) _onTrackEnded();
    });
  }

  void _scheduleSave() {
    // 5 秒节流写库，避免高频进度写 SQLite。
    _saveTimer ??= Timer(const Duration(seconds: 5), () {
      _saveTimer = null;
      final t = state.current;
      if (t != null) {
        AppDatabase.instance.savePlaybackState(
          playlistId: state.playlistId,
          trackId: t.id,
          positionMs: state.positionMs,
          volume: state.volume,
        );
      }
    });
  }

  void _onTrackEnded() {
    final s = state;
    if (s.mode == PlaybackMode.singleLoop || s.queue.isEmpty) {
      if (s.mode == PlaybackMode.singleLoop) {
        _player!.seek(Duration.zero);
        _player!.play();
      }
      return;
    }
    playNext();
  }

  // ---------- 队列操作 ----------

  Future<void> playTracks(List<Track> tracks,
      {int startIndex = 0, required String playlistId}) async {
    if (tracks.isEmpty) return;
    _playedCycle.clear();
    _history.clear();
    state = state.copyWith(
      queue: tracks,
      index: startIndex.clamp(0, tracks.length - 1),
      playlistId: playlistId,
    );
    await _playCurrent();
  }

  Future<void> enqueue(Track track) async {
    final queue = [...state.queue, track];
    state = state.copyWith(queue: queue);
    if (state.index < 0) {
      state = state.copyWith(index: 0);
      await _playCurrent();
    }
  }

  /// 追加到队列末尾并立即跳到该曲播放（搜索页点播用）。
  Future<void> enqueueAndPlay(Track track) async {
    final queue = [...state.queue, track];
    state = state.copyWith(queue: queue, index: queue.length - 1);
    await _playCurrent();
  }

  Future<void> playAt(int index) async {
    if (index < 0 || index >= state.queue.length) return;
    state = state.copyWith(index: index);
    await _playCurrent();
  }

  void removeFromQueue(int index) {
    final queue = [...state.queue];
    if (index < 0 || index >= queue.length) return;
    queue.removeAt(index);
    var currentIndex = state.index;
    if (index < currentIndex) currentIndex--;
    else if (index == currentIndex) currentIndex = -1;
    state = state.copyWith(queue: queue, index: currentIndex);
  }

  void clearQueue() {
    _player?.stop();
    state = state.copyWith(queue: const [], index: -1);
  }

  // ---------- 播放控制 ----------

  Future<void> _playCurrent() async {
    final track = state.current;
    if (track == null || _player == null) return;
    _playedCycle.add(state.index);
    _history.add(state.index);
    await _player!.open(Media(track.path));
    await _player!.setVolume((state.volume * 100).round().toDouble());
    await _player!.play();
  }

  Future<void> play() async => _player?.play();
  Future<void> pause() async => _player?.pause();
  Future<void> toggle() async => state.playing ? pause() : play();

  Future<void> seek(int milliseconds) async {
    await _player?.seek(Duration(milliseconds: milliseconds));
  }

  Future<void> setVolume(double volume) async {
    final v = volume.clamp(0.0, 1.0);
    state = state.copyWith(volume: v);
    await _player?.setVolume((v * 100).round().toDouble());
    await AppDatabase.instance.saveSetting('volume', v);
  }

  void playNext() {
    final s = state;
    if (s.queue.isEmpty) return;
    int next;
    if (s.mode == PlaybackMode.shuffle) {
      // 一轮之内不重复；全播完重置已播集合。
      final remaining = [
        for (var i = 0; i < s.queue.length; i++)
          if (!_playedCycle.contains(i)) i
      ];
      if (remaining.isEmpty) {
        _playedCycle.clear();
        remaining.addAll(List.generate(s.queue.length, (i) => i));
      }
      next = remaining[Random().nextInt(remaining.length)];
    } else {
      next = (s.index + 1) % s.queue.length;
    }
    playAt(next);
  }

  void playPrevious() {
    final s = state;
    if (s.queue.isEmpty) return;
    // 随机模式按历史栈回退（对应 Python 版 _history）。
    if (s.mode == PlaybackMode.shuffle && _history.length >= 2) {
      _history.removeLast();
      playAt(_history.removeLast());
      return;
    }
    playAt((s.index - 1 + s.queue.length) % s.queue.length);
  }

  void setMode(PlaybackMode mode) {
    state = state.copyWith(mode: mode);
    AppDatabase.instance.saveSetting('playback_mode', playbackModeName(mode));
    if (_player != null) {
      _player!.setShuffle(false); // 乱序逻辑在控制器内，不用 mpv 内建
      _player!.setPlaylistMode(
        mode == PlaybackMode.singleLoop
            ? PlaylistMode.single
            : PlaylistMode.loop,
      );
    }
  }

  // ---------- 会话恢复 ----------

  Future<void> restoreSession(List<Track> tracks) async {
    final db = AppDatabase.instance;
    final saved = await db.loadPlaybackState();
    if (saved.isEmpty || tracks.isEmpty) return;
    final trackId = saved['track_id'] as String? ?? '';
    final idx = tracks.indexWhere((t) => t.id == trackId);
    state = state.copyWith(
      queue: tracks,
      index: idx >= 0 ? idx : 0,
      volume: ((saved['volume'] ?? 0.7) as num).toDouble(),
      positionMs: (saved['position_ms'] ?? 0) as int,
      playlistId: (saved['playlist_id'] ?? 'default') as String,
    );
    // 恢复后不自动播放（与 Python 版一致），进度在加载完成时补 seek。
    if (idx >= 0) {
      final track = tracks[idx];
      final pos = (saved['position_ms'] ?? 0) as int;
      await _player!.open(Media(track.path), play: false);
      await _player!.setVolume((state.volume * 100).round().toDouble());
      if (pos > 0) {
        await _player!.seek(Duration(milliseconds: pos));
      }
    }
  }

  Future<void> disposePlayer() async {
    final t = state.current;
    if (t != null) {
      await AppDatabase.instance.savePlaybackState(
        playlistId: state.playlistId,
        trackId: t.id,
        positionMs: state.positionMs,
        volume: state.volume,
      );
    }
    await _player?.dispose();
  }
}

final playerProvider =
    NotifierProvider<PlayerController, PlayerState>(PlayerController.new);
