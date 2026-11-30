/// 曲库 / 歌单服务 —— 对应 core/library.py。
/// 内存镜像 + 事务回写；默认歌单收编孤儿曲目；删歌单级联清理。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../models/track.dart';

class LibraryState {
  const LibraryState({
    this.tracks = const [],
    this.playlists = const [],
    this.playlistTracks = const {},
    this.selectedPlaylist = 'default',
  });

  final List<Track> tracks;
  final List<Playlist> playlists;
  final Map<String, List<String>> playlistTracks;
  final String selectedPlaylist;

  List<String> trackIdsOf(String playlistId) =>
      playlistTracks[playlistId] ?? const [];

  List<Track> tracksOf(String playlistId) {
    final ids = trackIdsOf(playlistId);
    final byId = {for (final t in tracks) t.id: t};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  LibraryState copyWith({
    List<Track>? tracks,
    List<Playlist>? playlists,
    Map<String, List<String>>? playlistTracks,
    String? selectedPlaylist,
  }) {
    return LibraryState(
      tracks: tracks ?? this.tracks,
      playlists: playlists ?? this.playlists,
      playlistTracks: playlistTracks ?? this.playlistTracks,
      selectedPlaylist: selectedPlaylist ?? this.selectedPlaylist,
    );
  }
}

class LibraryController extends AsyncNotifier<LibraryState> {
  @override
  Future<LibraryState> build() async {
    final db = AppDatabase.instance;
    var tracks = await db.loadTracks();
    var playlists = await db.loadPlaylists();
    final mapping = await db.loadPlaylistTracks();

    // 默认歌单不存在则创建；孤儿曲目一次性收编（对应 library_filed_into_default）。
    if (!playlists.any((p) => p.id == 'default')) {
      await db.createPlaylist(
          'default', '我的音乐', DateTime.now().toIso8601String());
      playlists = await db.loadPlaylists();
    }
    final filedIds = mapping['default']?.toSet() ?? <String>{};
    final orphans = [
      for (final t in tracks)
        if (!mapping.values.any((ids) => ids.contains(t.id)))
          t.id,
    ];
    if (orphans.isNotEmpty) {
      await db.replacePlaylistTracks(
          'default', [...mapping['default'] ?? [], ...orphans]);
      mapping['default'] = [
        ...(mapping['default'] ?? const []),
        ...orphans,
      ];
    }

    tracks = await db.loadTracks();
    playlists = await db.loadPlaylists();
    filedIds.clear();

    return LibraryState(
      tracks: tracks,
      playlists: playlists,
      playlistTracks: mapping,
      selectedPlaylist:
          playlists.isNotEmpty ? playlists.first.id : 'default',
    );
  }

  Future<void> selectPlaylist(String id) async {
    state = AsyncData((state.value ?? const LibraryState()).copyWith(selectedPlaylist: id));
  }

  Future<void> createPlaylist(String name) async {
    final db = AppDatabase.instance;
    final id =
        'pl_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    await db.createPlaylist(id, name, DateTime.now().toIso8601String());
    final s = state.value ?? const LibraryState();
    state = AsyncData(s.copyWith(
      playlists: [...s.playlists, Playlist(id: id, name: name, createdAt: '')],
      selectedPlaylist: id,
    ));
  }

  Future<void> deletePlaylist(String id) async {
    final db = AppDatabase.instance;
    final s = state.value ?? const LibraryState();
    if (id == 'default') return;
    // 删除只属于该歌单的曲目记录（文件保留，对应 Python 版语义）。
    final ownIds = s.trackIdsOf(id).toSet();
    for (final other in s.playlistTracks.entries) {
      if (other.key == id) continue;
      ownIds.removeAll(other.value.toSet());
    }
    for (final trackId in ownIds) {
      await db.deleteTrack(trackId);
    }
    await db.deletePlaylist(id);
    await refresh();
  }

  Future<void> addTrackToPlaylist(String playlistId, Track track) async {
    final db = AppDatabase.instance;
    await db.upsertTrack(track);
    final s = state.value ?? const LibraryState();
    final ids = s.trackIdsOf(playlistId);
    if (!ids.contains(track.id)) {
      ids.add(track.id);
      await db.replacePlaylistTracks(playlistId, ids);
    }
    await refresh();
  }

  Future<void> removeFromPlaylist(String playlistId, String trackId) async {
    final db = AppDatabase.instance;
    final s = state.value ?? const LibraryState();
    final ids =
        s.trackIdsOf(playlistId).where((id) => id != trackId).toList();
    await db.replacePlaylistTracks(playlistId, ids);
    await refresh();
  }

  /// 删除曲目：DB 记录 + 音频文件 + 无引用封面（Windows 句柄重试）。
  Future<void> deleteTrackWithFile(String trackId) async {
    final db = AppDatabase.instance;
    final s = state.value ?? const LibraryState();
    final track = s.tracks.where((t) => t.id == trackId).firstOrNull;
    if (track == null) return;
    // 从所有歌单移除。
    for (final pid in s.playlistTracks.keys) {
      await db.replacePlaylistTracks(
          pid, s.trackIdsOf(pid).where((id) => id != trackId).toList());
    }
    await db.deleteTrack(trackId);
    _deleteFileWithRetry(track.path);
    if (track.coverFile.isNotEmpty) {
      final stillUsed = (await db.loadTracks())
          .any((t) => t.coverFile == track.coverFile);
      if (!stillUsed) _deleteFileWithRetry(track.coverFile);
    }
    await refresh();
  }

  void _deleteFileWithRetry(String path) {
    final file = File(path);
    if (!file.existsSync()) return;
    for (var i = 0; i < 5; i++) {
      try {
        file.deleteSync();
        return;
      } catch (_) {
        // Windows：播放器句柄未释放，稍候重试。
        sleep(const Duration(milliseconds: 150));
      }
    }
  }

  Future<void> refresh() async {
    final db = AppDatabase.instance;
    final tracks = await db.loadTracks();
    final playlists = await db.loadPlaylists();
    final mapping = await db.loadPlaylistTracks();
    state = AsyncData((state.value ?? const LibraryState()).copyWith(
      tracks: tracks,
      playlists: playlists,
      playlistTracks: mapping,
    ));
  }
}

final libraryProvider =
    AsyncNotifierProvider<LibraryController, LibraryState>(
        LibraryController.new);
