import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/app_config.dart';

/// Owns the media plane for a one-to-one call. Signaling is supplied by the
/// authenticated groupIm WebSocket; audio/video packets never pass through
/// the Erlang server.
class WebRtcCallService {
  WebRtcCallService({
    this.onChanged,
    this.onSignal,
    this.onError,
    this.preferredCameraDeviceId,
    required this.iceServers,
  });

  final VoidCallback? onChanged;
  final void Function(String type, Map<String, dynamic> payload)? onSignal;
  final void Function(Object error)? onError;
  final String? preferredCameraDeviceId;
  final List<Map<String, dynamic>> iceServers;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _localVideoStream;
  MediaStream? _previewStream;
  MediaStream? _remoteStream;
  MediaStream? _remoteRendererStream;
  Future<MediaStream>? _remoteRendererStreamFuture;
  bool _renderersInitialized = false;
  bool _videoEnabled = false;
  bool _closed = false;
  bool _remoteDescriptionSet = false;
  String _connectionState = 'new';
  final List<RTCIceCandidate> _pendingIceCandidates = [];
  Timer? _statsTimer;
  bool _statsSampling = false;

  bool get hasLocalVideo => _videoEnabled && (_localVideoStream != null || _localStream?.getVideoTracks().isNotEmpty == true);
  bool get isReady => _peerConnection != null;
  String get connectionState => _connectionState;
  MediaStream? get localStream => _localVideoStream ?? _localStream ?? _previewStream;
  MediaStream? get remoteStream => _remoteStream;

  Map<String, dynamic> get _peerConfiguration => {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      ...iceServers,
    ],
    'sdpSemantics': 'unified-plan',
    'iceTransportPolicy': forceTurnRelay ? 'relay' : 'all',
  };

  Future<void> initialize() async {
    if (_renderersInitialized) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    localRenderer.onFirstFrameRendered = () {
      debugPrint(
        'WebRTC local first video frame: '
        '${localRenderer.videoWidth}x${localRenderer.videoHeight}',
      );
      onChanged?.call();
    };
    localRenderer.onResize = () {
      debugPrint(
        'WebRTC local video size: '
        '${localRenderer.videoWidth}x${localRenderer.videoHeight}',
      );
      onChanged?.call();
    };
    remoteRenderer.onFirstFrameRendered = () {
      debugPrint(
        'WebRTC remote first video frame: '
        '${remoteRenderer.videoWidth}x${remoteRenderer.videoHeight}',
      );
      onChanged?.call();
    };
    remoteRenderer.onResize = () {
      debugPrint(
        'WebRTC remote video size: '
        '${remoteRenderer.videoWidth}x${remoteRenderer.videoHeight}',
      );
      onChanged?.call();
    };
    _renderersInitialized = true;
  }

  /// Enumerates camera inputs exposed by the platform media backend.
  Future<List<MediaDeviceInfo>> listCameras() async {
    final devices = await navigator.mediaDevices.enumerateDevices();
    final cameras = devices.where((device) => device.kind == 'videoinput').toList();
    debugPrint('WebRTC camera enumeration: count=${cameras.length}, '
        'devices=${cameras.map((camera) => '${camera.label} [${camera.deviceId}]').join('; ')}');
    return cameras;
  }

  /// Requests camera permission once when needed so Windows can reveal device
  /// names/IDs, then enumerates again. The temporary stream is always released.
  Future<List<MediaDeviceInfo>> detectCameras() async {
    var cameras = await listCameras();
    if (cameras.isEmpty || cameras.every((camera) =>
        camera.deviceId.isEmpty || camera.label.trim().isEmpty)) {
      MediaStream? probe;
      try {
        probe = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': true,
        });
        debugPrint('WebRTC camera permission probe opened '
            '${probe.getVideoTracks().length} video track(s)');
      } catch (error) {
        debugPrint('Camera permission probe failed: $error');
      } finally {
        if (probe != null) {
          for (final track in probe.getTracks()) {
            await track.stop();
          }
          await probe.dispose();
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }
      cameras = await listCameras();
    }
    return cameras;
  }

  /// Opens a selected local camera without creating a peer connection.
  /// Windows camera drivers vary widely, so try a modest resolution first and
  /// retry without optional constraints before reporting a capture failure.
  Future<void> startPreview({String? deviceId}) async {
    if (_closed) throw StateError('通话服务已关闭');
    await initialize();
    if (_previewStream != null) await stopPreview();
    _videoEnabled = true;

    final selectedId = deviceId?.trim() ?? '';
    final attempts = <Map<String, dynamic>>[];
    if (selectedId.isNotEmpty) {
      attempts.add({
        'audio': false,
        'video': {
          'deviceId': selectedId,
          'width': {'ideal': 640},
          'height': {'ideal': 480},
        },
      });
      attempts.add({
        'audio': false,
        'video': {'deviceId': selectedId},
      });
    } else {
      attempts.add({
        'audio': false,
        'video': {
          'width': {'ideal': 640},
          'height': {'ideal': 480},
        },
      });
      attempts.add({'audio': false, 'video': true});
    }

    Object? lastError;
    for (var index = 0; index < attempts.length; index++) {
      try {
        debugPrint('WebRTC camera preview attempt ${index + 1}/${attempts.length}: '
            '${attempts[index]}');
        final stream = await navigator.mediaDevices.getUserMedia(attempts[index]);
        if (stream.getVideoTracks().isEmpty) {
          await stream.dispose();
          throw StateError('摄像头已打开，但没有返回视频轨道');
        }
        _previewStream = stream;
        localRenderer.srcObject = stream;
        debugPrint('WebRTC camera preview stream ready: '
            'tracks=${stream.getVideoTracks().length}, '
            'trackSettings=${stream.getVideoTracks().map((track) => track.getSettings()).toList()}');
        onChanged?.call();
        return;
      } catch (error) {
        lastError = error;
        debugPrint('WebRTC camera preview attempt ${index + 1} failed: $error');
        if (index + 1 < attempts.length) {
          await Future<void>.delayed(Duration(milliseconds: 350 * (index + 1)));
        }
      }
    }
    throw StateError('无法启动所选摄像头：$lastError');
  }

  /// Releases the active preview while keeping renderers available for another
  /// device selection attempt.
  Future<void> stopPreview() async {
    final local = _previewStream;
    _previewStream = null;
    if (_renderersInitialized) localRenderer.srcObject = null;
    if (local != null) {
      for (final track in local.getTracks()) {
        await track.stop();
      }
      await local.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    onChanged?.call();
  }

  Future<void> startOutgoing({
    required bool video,
  }) async {
    await _prepare(video: video);
    final pc = _peerConnection!;
    final offer = await pc.createOffer({
      'offerToReceiveAudio': 1,
      'offerToReceiveVideo': video ? 1 : 0,
    });
    debugPrint('WebRTC outgoing offer SDP:\n${offer.sdp}');
    _logSdpSummary('local offer', offer.sdp);
    await pc.setLocalDescription(offer);
    _sendSignal('offer', {
      'sdp': offer.sdp,
      'type': offer.type,
    });
  }

  /// Call after the user accepts an incoming call and before the remote offer
  /// is processed. This ensures microphone/camera permission is requested
  /// only after an explicit user action.
  Future<void> acceptIncoming({
    required bool video,
  }) async {
    await _prepare(video: video);
  }

  Future<void> handleSignal(
    String type,
    Map<String, dynamic> payload,
  ) async {
    try {
      switch (type) {
        case 'offer':
          final sdp = payload['sdp']?.toString();
          final descriptionType = payload['type']?.toString() ?? 'offer';
          if (sdp == null || sdp.isEmpty) {
            throw const FormatException('来电 SDP 为空');
          }
          if (_peerConnection == null) {
            await _prepare(video: _videoEnabled);
          }
          debugPrint('WebRTC incoming offer SDP:\n$sdp');
          _logSdpSummary('remote offer', sdp);
          _logSdpSummary('remote answer', sdp);
          await _peerConnection!.setRemoteDescription(
            RTCSessionDescription(sdp, descriptionType),
          );
          _remoteDescriptionSet = true;
          await _flushPendingIceCandidates();
          final answer = await _peerConnection!.createAnswer({
            'offerToReceiveAudio': 1,
            'offerToReceiveVideo': _videoEnabled ? 1 : 0,
          });
          debugPrint('WebRTC outgoing answer SDP:\n${answer.sdp}');
          _logSdpSummary('local answer', answer.sdp);
          await _peerConnection!.setLocalDescription(answer);
          _sendSignal('answer', {
            'sdp': answer.sdp,
            'type': answer.type,
          });
          break;

        case 'answer':
          final sdp = payload['sdp']?.toString();
          final descriptionType = payload['type']?.toString() ?? 'answer';
          if (sdp == null || sdp.isEmpty || _peerConnection == null) {
            throw const FormatException('通话应答无效');
          }
          await _peerConnection!.setRemoteDescription(
            RTCSessionDescription(sdp, descriptionType),
          );
          _remoteDescriptionSet = true;
          await _flushPendingIceCandidates();
          break;

        case 'ice':
          final candidate = payload['candidate']?.toString();
          if (candidate == null || candidate.isEmpty ||
              _peerConnection == null) {
            return;
          }
          final mid = payload['sdp_mid']?.toString();
          final line = payload['sdp_mline_index'];
          final iceCandidate = RTCIceCandidate(
            candidate,
            mid,
            line is int ? line : null,
          );
          if (_remoteDescriptionSet) {
            try {
              await _peerConnection!.addCandidate(iceCandidate);
              debugPrint('WebRTC remote ICE candidate added');
            } catch (error) {
              // A single stale/duplicate candidate must not tear down an
              // otherwise viable call. Keep the failure visible for diagnosis.
              debugPrint(
                'WebRTC remote ICE candidate rejected (continuing): '
                'mid=$mid, mline=$line, error=$error',
              );
            }
          } else {
            if (_pendingIceCandidates.length >= 256) {
              _pendingIceCandidates.removeAt(0);
              debugPrint('WebRTC pending ICE queue capped; oldest candidate dropped');
            }
            _pendingIceCandidates.add(iceCandidate);
            debugPrint(
              'WebRTC remote ICE candidate queued: '
              'pending=${_pendingIceCandidates.length}',
            );
          }
          break;

        default:
          throw FormatException('未知通话信令类型：$type');
      }
    } catch (error) {
      onError?.call(error);
      rethrow;
    }
  }

  Future<MediaStream> _openWindowsCamera(
    Map<String, dynamic> selectedConstraints, {
    required bool fallbackToDefault,
  }) async {
    // The Windows preview log proves that this camera backend rejects the
    // ideal width/height constraints but succeeds with deviceId alone.
    // Keep that exact working form in the call path as well.
    final attempts = <dynamic>[selectedConstraints];
    final selectedId = selectedConstraints['deviceId']?.toString() ?? '';
    if (selectedId.isNotEmpty) {
      attempts.add({'deviceId': selectedId});
    }
    if (fallbackToDefault) {
      attempts.add(true);
    } else if (selectedId.isEmpty) {
      attempts.add(true);
    }

    Object? lastError;
    for (var index = 0; index < attempts.length; index++) {
      for (var retry = 0; retry < 2; retry++) {
        MediaStream? stream;
        try {
          debugPrint(
            'WebRTC Windows call camera attempt ${index + 1}/${attempts.length}, '
            'retry ${retry + 1}/2: ${attempts[index]}',
          );
          stream = await navigator.mediaDevices.getUserMedia({
            'audio': false,
            'video': attempts[index],
          });
          final tracks = stream.getVideoTracks();
          if (tracks.isNotEmpty) {
            debugPrint(
              'WebRTC Windows call camera ready: tracks=${tracks.length}, '
              'settings=${tracks.map((track) => track.getSettings()).toList()}',
            );
            return stream;
          }
          throw StateError('摄像头采集成功，但没有返回视频轨道');
        } catch (error) {
          lastError = error;
          debugPrint('WebRTC Windows call camera attempt failed: $error');
          if (stream != null) {
            for (final track in stream.getTracks()) {
              try {
                await track.stop();
              } catch (_) {}
            }
            try {
              await stream.dispose();
            } catch (_) {}
          }
          if (retry == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        }
      }
    }
    throw StateError('Windows 摄像头无法生成视频轨道：$lastError');
  }

  Future<void> _prepare({required bool video}) async {
    if (_closed) throw StateError('通话服务已关闭');
    await initialize();
    _videoEnabled = video;

    // Windows capture is intentionally split into independent requests.
    // On some Windows camera backends, getUserMedia(audio:true, video:true)
    // returns only the microphone even though video-only preview succeeds.
    // Keeping the source streams separate also avoids losing the video track
    // when the plugin constructs a mixed stream.
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    if (_localStream == null && _localVideoStream == null) {
      final selectedCamera = isWindows
          ? (preferredCameraDeviceId?.trim() ?? '')
          : '';
      final videoConstraints = <String, dynamic>{
        if (selectedCamera.isNotEmpty) 'deviceId': selectedCamera,
        if (!isWindows &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS))
          'facingMode': 'user',
        'width': {'ideal': 640},
        'height': {'ideal': 480},
      };

      if (isWindows) {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': false,
        });
        if (video) {
          _localVideoStream = await _openWindowsCamera(
            videoConstraints,
            fallbackToDefault: selectedCamera.isNotEmpty,
          );
        }
      } else {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': video ? videoConstraints : false,
        });
      }
    }

    final audioTracks = _localStream?.getAudioTracks() ?? <MediaStreamTrack>[];
    final videoTracks = [
      ...?_localVideoStream?.getVideoTracks(),
      ...?_localStream?.getVideoTracks(),
    ];
    debugPrint(
      'WebRTC local media ready: platform=$defaultTargetPlatform, '
      'audioTracks=${audioTracks.length}, '
      'videoTracks=${videoTracks.length}, '
      'audioIds=${audioTracks.map((track) => track.id).toList()}, '
      'videoIds=${videoTracks.map((track) => track.id).toList()}, '
      'videoEnabled=$video, separateWindowsVideo=${_localVideoStream != null}',
    );
    localRenderer.srcObject = _localVideoStream ?? _localStream;

    _peerConnection ??= await createPeerConnection(_peerConfiguration);
    final pc = _peerConnection!;

    pc.onIceCandidate = (candidate) {
      if (_closed) return;
      final value = candidate.candidate;
      if (value == null || value.isEmpty) return;
      final candidateType = RegExp(r' typ (host|srflx|relay)')
          .firstMatch(value)?.group(1) ?? 'unknown';
      debugPrint('WebRTC local ICE candidate: type=$candidateType');
      _sendSignal('ice', {
        'candidate': value,
        'sdp_mid': candidate.sdpMid,
        'sdp_mline_index': candidate.sdpMLineIndex,
      });
    };

    pc.onTrack = (event) async {
      if (_closed) return;
      // Keep the peer-connection-owned remote stream for call bookkeeping.
      // On Windows, flutter_webrtc 1.8.0's Unified-Plan OnTrack path exposes
      // stream metadata but does not consistently register that stream in the
      // native renderer's remote-stream lookup. A renderer can therefore stay
      // unattached even while inbound RTP is decoded. Mirror the received
      // tracks into an app-owned local stream so the native texture can resolve
      // it through the stable local-stream registry.
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
      } else {
        final existingRemote = _remoteStream;
        final remote = existingRemote ?? await createLocalMediaStream(
          'groupim-remote',
        );
        if (_closed) {
          if (existingRemote == null) await remote.dispose();
          return;
        }
        final alreadyAdded = remote.getTracks().any(
          (track) => track.id == event.track.id,
        );
        if (!alreadyAdded) {
          await remote.addTrack(event.track);
        }
        if (_closed) {
          if (existingRemote == null) await remote.dispose();
          return;
        }
        _remoteStream = remote;
      }

      if (_closed) return;
      if (_renderersInitialized) {
        if (defaultTargetPlatform == TargetPlatform.windows &&
            event.track.kind == 'video') {
          final renderStream = _remoteRendererStream ??
              await (_remoteRendererStreamFuture ??= createLocalMediaStream(
                'groupim-remote-render',
              ));
          if (_closed) {
            if (_remoteRendererStream == null) await renderStream.dispose();
            return;
          }
          _remoteRendererStream = renderStream;
          final alreadyAdded = renderStream.getVideoTracks().any(
            (track) => track.id == event.track.id,
          );
          if (!alreadyAdded) {
            await renderStream.addTrack(event.track);
          }
          if (_closed) return;
          // Await the native method call and bind this exact video track,
          // rather than relying on a remote stream ownerTag lookup.
          await remoteRenderer.setSrcObject(
            stream: renderStream,
            trackId: event.track.id,
          );
          debugPrint(
            'WebRTC Windows remote renderer attached: '
            'textureId=${remoteRenderer.textureId}, '
            'streamId=${renderStream.id}, '
            'videoTrackId=${event.track.id}, '
            'renderVideo=${remoteRenderer.renderVideo}, '
            'videoTracks=${renderStream.getVideoTracks().map((track) => track.id).toList()}',
          );
        } else {
          remoteRenderer.srcObject = _remoteStream;
        }
      }
      debugPrint(
        'WebRTC remote track received: kind=${event.track.kind}, '
        'id=${event.track.id}, enabled=${event.track.enabled}, '
        'streamIds=${event.streams.map((stream) => stream.id).toList()}, '
        'remoteTrackKinds=${_remoteStream?.getTracks().map((track) => track.kind).toList()}, '
        'remoteTracks=${_remoteStream?.getTracks().length ?? 0}',
      );
      onChanged?.call();
    };

    pc.onConnectionState = (state) {
      if (_closed) return;
      // flutter_webrtc Windows may stringify this enum as
      // "RTCPeerConnectionState.RTCPeerConnectionStateConnected" rather
      // than simply "connected". Normalize both forms before exposing it
      // to the controller's state machine.
      final rawState = state.toString().split('.').last.toLowerCase();
      final nextState = rawState.replaceFirst(
        'rtcpeerconnectionstate',
        '',
      );
      if (_connectionState != nextState) {
        debugPrint(
          'WebRTC peer connection state: '
          '$_connectionState -> $nextState',
        );
        _connectionState = nextState;
        onChanged?.call();
      }
    };
    pc.onIceConnectionState = (state) {
      debugPrint('WebRTC ICE connection state: $state');
    };
    pc.onIceGatheringState = (state) {
      debugPrint('WebRTC ICE gathering state: $state');
    };
    pc.onSignalingState = (state) {
      debugPrint('WebRTC signaling state: $state');
    };

    final senders = await pc.getSenders();
    final mediaSources = <MediaStream>[
      ?_localStream,
      ?_localVideoStream,
    ];
    for (final source in mediaSources) {
      for (final track in source.getTracks()) {
        final alreadyAdded = senders.any((sender) => sender.track?.id == track.id);
        if (!alreadyAdded) {
          await pc.addTrack(track, source);
          debugPrint('WebRTC local track added: kind=${track.kind}, '
              'enabled=${track.enabled}');
        }
      }
    }
    final activeSenders = await pc.getSenders();
    debugPrint(
      'WebRTC peer senders after media setup: '
      '${activeSenders.map((sender) => '${sender.track?.kind ?? 'null'}:${sender.track?.id ?? 'no-track'}').toList()}',
    );
    _startStatsMonitoring(pc);
    onChanged?.call();
  }

  void _startStatsMonitoring(RTCPeerConnection pc) {
    _statsTimer?.cancel();
    debugPrint(
      'WebRTC RTP stats monitoring started: '
      'platform=$defaultTargetPlatform, interval=2000ms',
    );
    _statsTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _sampleRtpStats(pc),
    );
    _sampleRtpStats(pc);
  }

  Future<void> _sampleRtpStats(RTCPeerConnection pc) async {
    if (_closed || _statsSampling || !identical(_peerConnection, pc)) return;
    _statsSampling = true;
    try {
      final reports = await pc.getStats();
      if (_closed || !identical(_peerConnection, pc)) return;

      var videoReports = 0;
      for (final report in reports) {
        final type = report.type.toLowerCase();
        if (type != 'inbound-rtp' && type != 'outbound-rtp') continue;

        final values = report.values;
        final kind = (values['kind'] ?? values['mediaType'] ?? '').toString();
        if (kind.toLowerCase() == 'audio') continue;
        videoReports++;

        String field(String name) {
          final value = values[name];
          return value == null ? '-' : value.toString();
        }

        debugPrint(
          'WebRTC RTP stats: '
          'platform=$defaultTargetPlatform, '
          'type=$type, kind=${kind.isEmpty ? 'unknown' : kind}, '
          'timestamp=${report.timestamp}, '
          'bytesSent=${field('bytesSent')}, '
          'bytesReceived=${field('bytesReceived')}, '
          'packetsSent=${field('packetsSent')}, '
          'packetsReceived=${field('packetsReceived')}, '
          'framesEncoded=${field('framesEncoded')}, '
          'framesSent=${field('framesSent')}, '
          'framesReceived=${field('framesReceived')}, '
          'framesDecoded=${field('framesDecoded')}, '
          'framesDropped=${field('framesDropped')}, '
          'trackIdentifier=${field('trackIdentifier')}',
        );
      }

      if (videoReports == 0) {
        debugPrint(
          'WebRTC RTP stats: platform=$defaultTargetPlatform, '
          'no inbound/outbound video RTP report yet '
          '(totalReports=${reports.length})',
        );
      }
    } catch (error) {
      if (!_closed) {
        debugPrint('WebRTC RTP stats sampling failed: $error');
      }
    } finally {
      _statsSampling = false;
    }
  }

  void _logSdpSummary(String stage, String? sdp) {
    if (sdp == null || sdp.isEmpty) {
      debugPrint('WebRTC $stage SDP summary: <empty>');
      return;
    }
    final mediaLines = sdp
        .split(RegExp(r'\r?\n'))
        .where((line) =>
            line.startsWith('m=') ||
            line.startsWith('a=mid:') ||
            line == 'a=sendrecv' ||
            line == 'a=sendonly' ||
            line == 'a=recvonly' ||
            line == 'a=inactive')
        .toList();
    debugPrint('WebRTC $stage SDP media summary:\n${mediaLines.join('\n')}');
  }

  Future<void> _flushPendingIceCandidates() async {
    final pc = _peerConnection;
    if (pc == null || !_remoteDescriptionSet || _pendingIceCandidates.isEmpty) {
      return;
    }
    final pending = List<RTCIceCandidate>.from(_pendingIceCandidates);
    _pendingIceCandidates.clear();
    var added = 0;
    var rejected = 0;
    for (final candidate in pending) {
      try {
        await pc.addCandidate(candidate);
        added++;
      } catch (error) {
        rejected++;
        debugPrint(
          'WebRTC queued ICE candidate rejected (continuing): '
          'mid=${candidate.sdpMid}, mline=${candidate.sdpMLineIndex}, '
          'error=$error',
        );
      }
    }
    debugPrint(
      'WebRTC pending ICE flush complete: '
      'added=$added, rejected=$rejected, total=${pending.length}',
    );
  }

  void _sendSignal(String type, Map<String, dynamic> payload) {
    if (_closed) return;
    onSignal?.call(type, payload);
  }

  Future<void> setMicrophoneEnabled(bool enabled) async {
    for (final track in _localStream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = enabled;
    }
  }

  Future<void> setCameraEnabled(bool enabled) async {
    for (final track in [
      ...?_localVideoStream?.getVideoTracks(),
      ...?_localStream?.getVideoTracks(),
    ]) {
      track.enabled = enabled;
    }
  }

  Future<void> switchCamera() async {
    final tracks = [
      ...?_localVideoStream?.getVideoTracks(),
      ...?_localStream?.getVideoTracks(),
    ];
    if (tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _statsTimer?.cancel();
    _statsTimer = null;
    final pc = _peerConnection;
    _peerConnection = null;
    _remoteDescriptionSet = false;
    _pendingIceCandidates.clear();
    _connectionState = 'closed';
    if (pc != null) {
      pc.onIceCandidate = null;
      pc.onTrack = null;
      pc.onConnectionState = null;
      await pc.close();
    }

    final local = _localStream;
    final localVideo = _localVideoStream;
    final preview = _previewStream;
    _localStream = null;
    _localVideoStream = null;
    _previewStream = null;
    final disposedStreams = <MediaStream>{};
    for (final stream in [local, localVideo, preview].whereType<MediaStream>()) {
      if (!disposedStreams.add(stream)) continue;
      for (final track in stream.getTracks()) {
        try {
          await track.stop();
        } catch (error) {
          debugPrint('WebRTC track stop ignored: $error');
        }
      }
      try {
        await stream.dispose();
      } catch (error) {
        debugPrint('WebRTC stream dispose ignored: $error');
      }
    }

    final remoteStreams = <MediaStream?>[
      _remoteStream,
      _remoteRendererStream,
    ];
    _remoteStream = null;
    _remoteRendererStream = null;
    _remoteRendererStreamFuture = null;
    for (final remote in remoteStreams.whereType<MediaStream>()) {
      if (!disposedStreams.add(remote)) continue;
      try {
        await remote.dispose();
      } catch (error) {
        debugPrint('WebRTC remote stream dispose ignored: $error');
      }
    }

    if (_renderersInitialized) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
      localRenderer.onFirstFrameRendered = null;
      localRenderer.onResize = null;
      remoteRenderer.onFirstFrameRendered = null;
      remoteRenderer.onResize = null;
      await localRenderer.dispose();
      await remoteRenderer.dispose();
      _renderersInitialized = false;
    }
    onChanged?.call();
  }
}
