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
  });

  final VoidCallback? onChanged;
  final void Function(String type, Map<String, dynamic> payload)? onSignal;
  final void Function(Object error)? onError;
  final String? preferredCameraDeviceId;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  bool _renderersInitialized = false;
  bool _videoEnabled = false;
  bool _closed = false;
  bool _remoteDescriptionSet = false;
  String _connectionState = 'new';
  final List<RTCIceCandidate> _pendingIceCandidates = [];

  bool get hasLocalVideo => _videoEnabled && _localStream != null;
  bool get isReady => _peerConnection != null;
  String get connectionState => _connectionState;
  MediaStream? get localStream => _localStream;
  MediaStream? get remoteStream => _remoteStream;

  static Map<String, dynamic> get _peerConfiguration => {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      if (turnUrl.isNotEmpty)
        {
          'urls': turnUrl,
          if (turnUsername.isNotEmpty) 'username': turnUsername,
          if (turnCredential.isNotEmpty) 'credential': turnCredential,
        },
    ],
    'sdpSemantics': 'unified-plan',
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
    if (_localStream != null) await stopPreview();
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
        _localStream = stream;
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
    final local = _localStream;
    _localStream = null;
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
            await _peerConnection!.addCandidate(iceCandidate);
            debugPrint('WebRTC remote ICE candidate added');
          } else {
            _pendingIceCandidates.add(iceCandidate);
            debugPrint('WebRTC remote ICE candidate queued');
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

  Future<void> _prepare({required bool video}) async {
    if (_closed) throw StateError('通话服务已关闭');
    await initialize();
    _videoEnabled = video;

    // A call must always acquire its own complete media set. In particular,
    // never reuse a camera-preview stream (which is intentionally video-only)
    // as a call stream, otherwise the microphone sender is missing.
    if (_localStream == null) {
      final isWindows = defaultTargetPlatform == TargetPlatform.windows;
      final selectedCamera = isWindows
          ? (preferredCameraDeviceId?.trim() ?? '')
          : '';
      final videoConstraints = <String, dynamic>{
        // Use the same enumerated Windows camera device that succeeded in
        // the preview dialog. Windows' implicit default device is unreliable
        // on some UVC/virtual-camera drivers.
        if (video && selectedCamera.isNotEmpty)
          'deviceId': selectedCamera,
        if (video &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS))
          'facingMode': 'user',
        'width': {'ideal': 640},
        'height': {'ideal': 480},
      };
      try {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': video ? videoConstraints : false,
        });
      } catch (error) {
        if (!video || selectedCamera.isEmpty) rethrow;
        debugPrint('WebRTC selected Windows camera failed, retry default: $error');
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': {
            'width': {'ideal': 640},
            'height': {'ideal': 480},
          },
        });
      }
    }
    debugPrint(
      'WebRTC local media ready: audioTracks=${_localStream!.getAudioTracks().length}, '
      'videoTracks=${_localStream!.getVideoTracks().length}',
    );
    localRenderer.srcObject = _localStream;

    _peerConnection ??= await createPeerConnection(_peerConfiguration);
    final pc = _peerConnection!;

    pc.onIceCandidate = (candidate) {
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
      // Some native WebRTC backends report streamless tracks. Do not silently
      // drop them: create a remote MediaStream and attach audio/video tracks.
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
      } else {
        final remote = _remoteStream ?? await createLocalMediaStream(
          'groupim-remote',
        );
        final alreadyAdded = remote.getTracks().any(
          (track) => track.id == event.track.id,
        );
        if (!alreadyAdded) {
          await remote.addTrack(event.track);
        }
        _remoteStream = remote;
      }
      if (_renderersInitialized) {
        remoteRenderer.srcObject = _remoteStream;
      }
      debugPrint(
        'WebRTC remote track: kind=${event.track.kind}, '
        'enabled=${event.track.enabled}, '
        'remoteTracks=${_remoteStream?.getTracks().length ?? 0}',
      );
      onChanged?.call();
    };

    pc.onConnectionState = (state) {
      _connectionState = state.toString().split('.').last;
      debugPrint('WebRTC peer connection state: $_connectionState');
      onChanged?.call();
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
    for (final track in _localStream!.getTracks()) {
      final alreadyAdded = senders.any((sender) => sender.track?.id == track.id);
      if (!alreadyAdded) {
        await pc.addTrack(track, _localStream!);
        debugPrint('WebRTC local track added: kind=${track.kind}, '
            'enabled=${track.enabled}');
      }
    }
    onChanged?.call();
  }

  Future<void> _flushPendingIceCandidates() async {
    final pc = _peerConnection;
    if (pc == null || !_remoteDescriptionSet || _pendingIceCandidates.isEmpty) {
      return;
    }
    final pending = List<RTCIceCandidate>.from(_pendingIceCandidates);
    _pendingIceCandidates.clear();
    for (final candidate in pending) {
      await pc.addCandidate(candidate);
    }
  }

  void _sendSignal(String type, Map<String, dynamic> payload) {
    onSignal?.call(type, payload);
  }

  Future<void> setMicrophoneEnabled(bool enabled) async {
    for (final track in _localStream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = enabled;
    }
  }

  Future<void> setCameraEnabled(bool enabled) async {
    for (final track in _localStream?.getVideoTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = enabled;
    }
  }

  Future<void> switchCamera() async {
    final tracks = _localStream?.getVideoTracks() ?? <MediaStreamTrack>[];
    if (tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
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
    _localStream = null;
    if (local != null) {
      for (final track in local.getTracks()) {
        await track.stop();
      }
      await local.dispose();
    }

    final remote = _remoteStream;
    _remoteStream = null;
    if (remote != null && !identical(remote, local)) {
      await remote.dispose();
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
