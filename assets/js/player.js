/* TT 播放器 Web 层：只负责解码与播放，不放业务逻辑。 */
(function () {
  'use strict';
  var video = document.getElementById('video');
  var errorBox = document.getElementById('error');
  var hls = null;
  var bridge = null;
  var adFilter = false;

  function emit(name, value) {
    if (bridge && typeof bridge.onEvent === 'function') {
      // QWebChannel 会把 null/undefined/NaN 序列化为 JSON null；PySide 槽函数
      // 收到 QJsonValue(null) 无法转成 PyObjectWrapper，会直接崩溃。统一转字符串。
      var payload = (value === null || value === undefined ||
        (typeof value === 'number' && !isFinite(value))) ? '' : String(value);
      try { bridge.onEvent(name, payload); } catch (e) {}
    }
  }

  function showError(message) {
    errorBox.textContent = message || '播放失败';
    errorBox.hidden = false;
    emit('error', message || '播放失败');
  }

  function clearError() {
    errorBox.hidden = true;
    errorBox.textContent = '';
  }

  function destroyHls() {
    if (hls) { try { hls.destroy(); } catch (e) {} hls = null; }
  }

  function load(url, headers) {
    clearError();
    destroyHls();
    video.pause();
    var opts = headers || {};
    if (url.indexOf('.m3u8') >= 0 && typeof Hls !== 'undefined' && Hls.isSupported()) {
      hls = new Hls({
        enableWorker: true,
        lowLatencyMode: false,
        maxBufferLength: 30,
        xhrSetup: function (xhr) {
          Object.keys(opts).forEach(function (key) {
            try { xhr.setRequestHeader(key, opts[key]); } catch (e) {}
          });
        }
      });
      hls.loadSource(url);
      hls.attachMedia(video);
      hls.on(Hls.Events.ERROR, function (event, data) {
        if (!data.fatal) return;
        if (data.type === Hls.ErrorTypes.NETWORK_ERROR) {
          hls.startLoad();
        } else if (data.type === Hls.ErrorTypes.MEDIA_ERROR) {
          hls.recoverMediaError();
        } else {
          destroyHls();
          showError('视频加载失败：' + (data.details || '未知错误'));
        }
      });
      hls.on(Hls.Events.MANIFEST_PARSED, function () { emit('ready', ''); });
    } else if (url.indexOf('.m3u8') >= 0 && video.canPlayType('application/vnd.apple.mpegurl')) {
      video.src = url;
      emit('ready', '');
    } else {
      video.src = url;
      video.load();
      emit('ready', '');
    }
  }

  video.addEventListener('timeupdate', function () {
    emit('position', Math.floor(video.currentTime * 1000));
  });
  video.addEventListener('durationchange', function () {
    emit('duration', Math.floor((video.duration || 0) * 1000));
  });
  video.addEventListener('play', function () { emit('state', 'playing'); });
  video.addEventListener('pause', function () { emit('state', 'paused'); });
  video.addEventListener('ended', function () { emit('ended', ''); });
  video.addEventListener('error', function () {
    var code = video.error ? video.error.code : 0;
    showError('视频解码失败（错误码 ' + code + '）');
  });

  new QWebChannel(qt.webChannelTransport, function (channel) {
    bridge = channel.objects.bridge;
    emit('bridgeReady', '');
  });

  window.ttPlayer = {
    load: load,
    play: function () { var p = video.play(); if (p && p.catch) p.catch(function () {}); },
    pause: function () { video.pause(); },
    seek: function (ms) { video.currentTime = ms / 1000; },
    setRate: function (rate) { video.playbackRate = Number(rate) || 1; },
    setVolume: function (value) { video.volume = Math.max(0, Math.min(1, Number(value))); },
    setMuted: function (muted) { video.muted = !!muted; },
    setFullscreen: function () {
      if (video.requestFullscreen) video.requestFullscreen();
      else if (video.webkitEnterFullscreen) video.webkitEnterFullscreen();
    },
    setAdFilter: function (enabled) { adFilter = !!enabled; },
    destroy: function () { destroyHls(); video.removeAttribute('src'); video.load(); }
  };
})();
