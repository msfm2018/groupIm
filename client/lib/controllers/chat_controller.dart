import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:http/http.dart' as http;
import 'package:rxflare/rxflare.dart';
import 'package:rxws/rxws.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:record/record.dart'
    show AudioRecorder, RecordConfig, AudioEncoder;

import '../core/app_config.dart';
import '../models/chat_message.dart';
import '../services/auth_service.dart';
import '../services/conversation_store.dart';
import '../services/local_message_store.dart';
import '../services/webrtc_call_service.dart';

class ChatController {
  final AuthService _authService = AuthService();
  final ConversationStore _conversationStore = ConversationStore();
  final LocalMessageStore _localMessages = LocalMessageStore();
  static const _pageSize = 30;
  static const _maxVisibleMessages = 90;
  bool _localHasMore = false;
  bool _serverHasMore = false;
  int _selectionGeneration = 0;
  final username = ''.rx;
  final nickname = ''.rx;
  final profile = RxState<Map<String, dynamic>>({});
  Completer<void>? _profileSaveCompleter;
  final token = ''.rx;

  final status = '未登录'.rx;
  final connected = false.rx;
  final loggedIn = false.rx;
  final uploading = false.rx;

  // 语音录制状态
  final recording = false.rx;
  final cancelling = false.rx; // 手指上滑到取消区
  final recordSeconds = 0.rx;
  AudioRecorder? _recorder;
  Timer? _recordTimer;
  DateTime? _recordStart;
  bool _starting = false;
  bool _stopRequested = false;

  // 好友通讯录（包含离线好友）；在线用户仅作为状态缓存，不直接展示为联系人。
  final friends = <Map<String, dynamic>>[].rxList;
  final onlineUsers = <Map<String, dynamic>>[].rxList;
  final publicGroupMembers = <Map<String, dynamic>>[].rxList;
  final publicGroupMembersLoading = false.rx;
  final publicGroupName = '公共群聊'.rx;
  final publicGroupAnnouncement = ''.rx;
  final pendingRequests = <Map<String, dynamic>>[].rxList;
  final privateGroups = <Map<String, dynamic>>[].rxList;
  final exitedGroups = <Map<String, dynamic>>[].rxList;
  final groupInvites = <Map<String, dynamic>>[].rxList;
  final groupMemberRows = <Map<String, dynamic>>[].rxList;
  final groupMembersGroupId = ''.rx;
  final messages = <ChatMessage>[].rxList;
  /// Latest known message per conversation, retained while switching chats.
  final conversationLastMessages = <String, ChatMessage>{}.rx;
  final historyHasMore = false.rx;
  final historyLoading = false.rx;
  Map<String, dynamic>? _historyCursor;
  bool _loadingOlderHistory = false;
  final selectedFriend = ''.rx;
  final Set<String> _locallyDeletedMessageKeys = <String>{};
  String? _localDeletionOwner;

  /// Per-device message-list membership, independent from the contacts list.
  final conversationIds = <String>[].rxList;
  /// Legacy/local hide markers are retained for backward compatibility.
  final hiddenConversationIds = <String>[].rxList;
  bool? _hasLocalConversationIndex;

  // One-to-one WebRTC call state.
  Player? _outgoingRingPlayer;
  String? _outgoingRingCallId;

  void _startIncomingAlert() {
    final id = _activeCallId;
    if (id == null) return;
    unawaited(_startCallRing(id, video: callMedia.value == 'video', incoming: true));
  }

  void _stopIncomingAlert() {
    unawaited(_stopOutgoingRing());
  }

  Future<void> _startOutgoingRing(String callId, {required bool video}) =>
      _startCallRing(callId, video: video, incoming: false);

  /// Shared looping ringtone for caller and receiver. Never affects WebRTC.
  Future<void> _startCallRing(String callId, {required bool video, required bool incoming}) async {
    final expectedState = incoming ? 'incoming' : 'outgoing';
    if (_activeCallId != callId || callState.value != expectedState) return;
    await _stopOutgoingRing();
    if (_activeCallId != callId || callState.value != expectedState) return;
    final preferences = await SharedPreferences.getInstance();
    if (!(preferences.getBool('groupim.call_ringtone_enabled') ?? true)) return;
    if (_activeCallId != callId || callState.value != expectedState) return;
    final player = Player();
    _outgoingRingPlayer = player;
    _outgoingRingCallId = callId;
    bool current() => identical(_outgoingRingPlayer, player) &&
        _outgoingRingCallId == callId && _activeCallId == callId &&
        callState.value == expectedState;
    try {
      await player.setPlaylistMode(PlaylistMode.single);
      if (!current()) return;
      await player.open(Media(video
          ? 'asset:///assets/video_call.mp3'
          : 'asset:///assets/call_ring.mp3'), play: false);
      if (!current()) return;
      await player.play();
      if (!current()) {
        try { await player.stop(); } catch (_) {}
      }
    } catch (error) {
      debugPrint('通话铃声播放失败：$error');
      if (identical(_outgoingRingPlayer, player)) {
        await _stopOutgoingRing();
      }
    }
  }

  Future<void> _stopOutgoingRing() async {
    final player = _outgoingRingPlayer;
    _outgoingRingPlayer = null;
    _outgoingRingCallId = null;
    if (player == null) return;
    try {
      await player.stop();
    } catch (error) {
      debugPrint('停止拨号铃声失败：$error');
    } finally {
      try {
        await player.dispose();
      } catch (error) {
        debugPrint('释放拨号铃声播放器失败：$error');
      }
    }
  }

  final callState = 'idle'.rx; // idle, outgoing, incoming, connecting, connected
  final callPeerId = ''.rx;
  final callMedia = 'audio'.rx;
  final callStatus = ''.rx;
  String? _activeCallId;
  Timer? _callDisconnectTimer;
  Future<void> _callSignalQueue = Future<void>.value();
  WebRtcCallService? _callService;
  List<Map<String, dynamic>>? _callIceServers;
  List<Map<String, dynamic>>? _cachedIceServers;
  DateTime? _cachedIceExpiry;
  final Map<String, Completer<Map<String, dynamic>>> _pendingIceConfigRequests = {};
  final callMicrophoneEnabled = true.rx;
  final callCameraEnabled = true.rx;
  String? preferredCameraDeviceId;

  void setPreferredCameraDevice(String? deviceId) {
    preferredCameraDeviceId = deviceId?.trim().isNotEmpty == true ? deviceId!.trim() : null;
    debugPrint('Preferred call camera device: ${preferredCameraDeviceId ?? 'system default'}');
  }

  WebRtcCallService? get activeCallService => _callService;

  Future<void> toggleCallMicrophone() async {
    callMicrophoneEnabled.value = !callMicrophoneEnabled.value;
    await _callService?.setMicrophoneEnabled(callMicrophoneEnabled.value);
  }

  Future<void> toggleCallCamera() async {
    callCameraEnabled.value = !callCameraEnabled.value;
    await _callService?.setCameraEnabled(callCameraEnabled.value);
  }

  Future<void> switchCallCamera() async {
    await _callService?.switchCamera();
  }

  /// 会话未读数量：peerId -> count
  final unread = <String, int>{}.rx;

  WsClient? _ws;
  String? _deviceId;

  StreamSubscription? _messageSub;
  StreamSubscription? _openSub;
  StreamSubscription? _closeSub;
  StreamSubscription? _errorSub;
  StreamSubscription? _stateSub;

  Future<void> login(String name, String password) async {
    try {
      status.value = '正在登录...';
      final response = await _authService.login(name, password);
      if (!response.isSuccess) {
        status.value = response.data['msg']?.toString() ?? '登录失败';
        return;
      }

      final data = response.data;
      username.value = data['user_id'] ?? data['user'];
      nickname.value = data['nickname'] ?? username.value;
      token.value = data['token'];
      await _loadLocalDeletedMessages();
      await _loadLocallyHiddenConversations();
      await _loadLocalConversationIndex();
      await _loadLocalConversationLastMessages();
      loggedIn.value = true;
      await connect();
    } catch (e) {
      status.value = '登录异常：$e';
    }
  }

  Future<void> register(
    String name,
    String password,
    String displayName,
  ) async {
    try {
      status.value = '正在创建账号...';
      final response = await _authService.register(
        name, password, displayName,
      );
      if (!response.isSuccess) {
        status.value = response.data['msg']?.toString() ?? '注册失败';
        return;
      }
      status.value = '注册成功，正在登录...';
      await login(name, password);
    } catch (e) {
      status.value = '注册异常：$e';
    }
  }

  Future<void> connect() async {
    try {
      status.value = '正在连接...';

      final client = createWsClient();
      _ws = client;

      _messageSub = client.onMessage.listen(_onMessage);

      _openSub = client.onOpen.listen((_) async {
        status.value = 'WebSocket 已连接，正在认证...';
        final deviceId = await _getOrCreateDeviceId();
        client.sendJson({
          'type': 'auth',
          'token': token.value,
          'device_id': deviceId,
        });
      });

      _closeSub = client.onClose.listen((_) {
        _failPendingIceConfigRequests(StateError('WebSocket 已断开'));
        _cachedIceServers = null;
        _cachedIceExpiry = null;
        _callIceServers = null;
        connected.value = false;
        status.value = '连接已断开';
        if (callState.value != 'idle') {
          callStatus.value = '信令连接断开，通话已结束';
          unawaited(_finishCall());
        }
      });

      _errorSub = client.onError.listen((error) {
        status.value = '连接错误：$error';
      });

      _stateSub = client.onState.listen((state) {
        debugPrint('WebSocket State: $state');
      });

      // Token 通过连接后的首帧发送，不出现在 URL 中。
      await client.connect(Uri.parse(wsBase).toString());
    } catch (e) {
      connected.value = false;
      status.value = 'WebSocket 连接失败：$e';
    }
  }

  Future<String> _getOrCreateDeviceId() async {
    final cached = _deviceId;
    if (cached != null && cached.isNotEmpty) return cached;

    final preferences = await SharedPreferences.getInstance();
    const key = 'groupim.device_id';
    final stored = preferences.getString(key);
    if (stored != null && stored.length >= 16) {
      _deviceId = stored;
      return stored;
    }

    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    final generated = base64UrlEncode(bytes).replaceAll('=', '');
    await preferences.setString(key, generated);
    _deviceId = generated;
    return generated;
  }

  void requestOnlineList() {
    if (!connected.value) return;
    requestProfile();
    _ws?.sendJson({'type': 'friend_list'});
    _ws?.sendJson({'type': 'online_list'});
    requestFriendRequests();
    requestPrivateGroups();
    requestGroupInvites();
  }

  void requestProfile() {
    if (connected.value) _ws?.sendJson({'type': 'profile_get'});
  }

  Future<void> saveProfile(Map<String, dynamic> values) async {
    if (!connected.value) throw StateError('尚未连接服务器');
    if (_profileSaveCompleter != null) throw StateError('正在保存个人资料');
    final completer = Completer<void>();
    _profileSaveCompleter = completer;
    _ws?.sendJson({'type': 'profile_update', ...values});
    try {
      await completer.future.timeout(const Duration(seconds: 10));
    } finally {
      _profileSaveCompleter = null;
    }
  }

  Future<String> uploadProfileAvatar(PlatformFile file) async {
    final ext = file.extension?.toLowerCase() ?? '';
    if (!const ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'].contains(ext)) {
      throw const FormatException('头像仅支持 JPG、PNG、GIF、WebP 或 BMP');
    }
    if (file.size <= 0 || file.size > 5 * 1024 * 1024) {
      throw const FormatException('头像大小不能超过 5MB');
    }
    final request = http.MultipartRequest('POST', Uri.parse('$httpBase/upload'))
      ..headers['Authorization'] = 'Bearer ${token.value}';
    if (file.bytes != null) {
      request.files.add(http.MultipartFile.fromBytes('file', file.bytes!, filename: file.name));
    } else if (file.path != null) {
      request.files.add(await http.MultipartFile.fromPath('file', file.path!, filename: file.name));
    } else {
      throw const FormatException('无法读取所选图片');
    }
    final response = await request.send();
    final body = await response.stream.bytesToString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    if (response.statusCode != 200 || data['code'] != 0 || data['kind'] != 'image') {
      throw StateError((data['msg'] ?? '头像上传失败').toString());
    }
    return data['url'].toString();
  }

  void requestPublicGroupMembers() {
    if (!connected.value) return;
    publicGroupMembersLoading.value = true;
    _ws?.sendJson({'type': 'public_group_members'});
    _ws?.sendJson({'type': 'public_group_info_get'});
  }

  void updatePublicGroupInfo(String name, String announcement) {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'public_group_info_update', 'name': name,
      'announcement': announcement});
  }

  void requestPrivateGroups() {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'group_list'});
  }

  void requestGroupInvites() {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'group_invite_list'});
  }

  void createPrivateGroup(String name) {
    final value = name.trim();
    if (connected.value && value.isNotEmpty) {
      _ws?.sendJson({'type': 'group_create', 'name': value});
    }
  }

  void inviteToGroup(String groupId, String userId) {
    final value = userId.trim();
    if (connected.value && value.isNotEmpty) {
      _ws?.sendJson({
        'type': 'group_invite', 'group_id': groupId, 'user_id': value,
      });
    }
  }

  void acceptGroupInvite(String groupId) {
    if (connected.value) {
      _ws?.sendJson({'type': 'group_invite_accept', 'group_id': groupId});
    }
  }

  void leavePrivateGroup(String groupId) {
    if (connected.value) {
      _ws?.sendJson({'type': 'group_leave', 'group_id': groupId});
    }
  }

  void requestGroupMembers(String groupId) {
    if (connected.value) {
      groupMembersGroupId.value = groupId;
      groupMemberRows.clear();
      _ws?.sendJson({'type': 'group_members', 'group_id': groupId});
    }
  }

  void kickGroupMember(String groupId, String userId) {
    if (connected.value) {
      _ws?.sendJson({
        'type': 'group_kick', 'group_id': groupId, 'user_id': userId,
      });
    }
  }

  void setGroupRole(String groupId, String userId, String role) {
    if (connected.value) {
      _ws?.sendJson({
        'type': 'group_set_role', 'group_id': groupId,
        'user_id': userId, 'role': role,
      });
    }
  }

  void transferGroupOwnership(String groupId, String userId) {
    if (connected.value) {
      _ws?.sendJson({
        'type': 'group_transfer_owner', 'group_id': groupId, 'user_id': userId,
      });
    }
  }

  void requestFriendRequests() {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'friend_requests'});
  }

  final Map<String, Completer<Map<String, dynamic>>> _friendSearches = {};
  Completer<void>? _friendRequestAck;

  Future<Map<String, dynamic>> searchFriend(String query) async {
    final id = query.trim();
    if (id.isEmpty) throw Exception('请输入用户 ID');
    if (!connected.value) throw Exception('尚未连接服务器');
    final requestId = _newCallId();
    final pending = Completer<Map<String, dynamic>>();
    _friendSearches[requestId] = pending;
    _ws!.sendJson({'type': 'friend_search', 'query': id, 'request_id': requestId});
    try {
      return await pending.future.timeout(const Duration(seconds: 10));
    } finally {
      _friendSearches.remove(requestId);
    }
  }

  Future<void> sendVerifiedFriendRequest(String id) async {
    if (!connected.value) throw Exception('尚未连接服务器');
    if (_friendRequestAck != null) throw Exception('正在发送申请');
    final pending = Completer<void>();
    _friendRequestAck = pending;
    sendFriendRequest(id);
    try {
      await pending.future.timeout(const Duration(seconds: 10));
    } finally {
      _friendRequestAck = null;
    }
  }

  void sendFriendRequest(String friendId) {
    final id = friendId.trim();
    if (!connected.value || id.isEmpty) return;
    _ws?.sendJson({'type': 'friend_request', 'friend_id': id});
  }

  void acceptFriendRequest(String friendId) {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'friend_accept', 'friend_id': friendId});
  }

  void rejectFriendRequest(String friendId) {
    if (!connected.value) return;
    _ws?.sendJson({'type': 'friend_reject', 'friend_id': friendId});
  }

  String _newCallId() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<List<Map<String, dynamic>>> _requestIceServers() async {
    final cached = _cachedIceServers;
    final expiry = _cachedIceExpiry;
    if (cached != null && expiry != null &&
        expiry.isAfter(DateTime.now().add(const Duration(minutes: 5)))) {
      debugPrint('[TURN] 使用缓存 ICE 配置，serverCount=${cached.length}');
      return List<Map<String, dynamic>>.from(cached);
    }
    if (!connected.value || _ws == null) {
      debugPrint('[TURN] 请求失败：WebSocket 未连接/未认证，connected=${connected.value}');
      throw StateError('WebSocket 尚未认证，无法获取 TURN 配置');
    }

    final requestId = _newCallId();
    final completer = Completer<Map<String, dynamic>>();
    _pendingIceConfigRequests[requestId] = completer;
    debugPrint('[TURN] 请求配置开始，requestId=$requestId');
    try {
      debugPrint('[TURN] 发送 rtc_ice_config_request，requestId=$requestId');
      _ws!.sendJson({
        'type': 'rtc_ice_config_request',
        'request_id': requestId,
      });
      final response = await completer.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          debugPrint('[TURN] 请求超时（10秒），requestId=$requestId');
          throw TimeoutException('获取 TURN 配置超时');
        },
      );
      final rawServers = response['ice_servers'];
      if (rawServers is! List) {
        throw const FormatException('服务器返回的 ICE 服务器列表无效');
      }
      final servers = rawServers
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      final hasTurn = servers.any((server) {
        final urls = server['urls']?.toString() ?? '';
        return urls.startsWith('turn:') &&
            (server['username']?.toString().isNotEmpty ?? false) &&
            (server['credential']?.toString().isNotEmpty ?? false);
      });
      if (!hasTurn) {
        throw const FormatException('服务器没有返回有效的 TURN 临时凭据');
      }
      final expiresAt = response['expires_at'];
      if (expiresAt is! int) {
        throw const FormatException('TURN 凭据缺少有效期');
      }
      _cachedIceServers = servers;
      _cachedIceExpiry = DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
      debugPrint('[TURN] 配置获取成功，requestId=$requestId，serverCount=${servers.length}，expiresAt=$expiresAt');
      return List<Map<String, dynamic>>.from(servers);
    } catch (error, stackTrace) {
      debugPrint('[TURN] 配置获取失败，requestId=$requestId，error=$error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    } finally {
      _pendingIceConfigRequests.remove(requestId);
    }
  }

  void _failPendingIceConfigRequests(Object error) {
    for (final completer in _pendingIceConfigRequests.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pendingIceConfigRequests.clear();
  }

  Future<void> startCall(String peerId, {bool video = false}) async {
    if (!connected.value || peerId.isEmpty || peerId == username.value ||
        peerId.startsWith('grp_') || peerId == groupPeerId) {
      callStatus.value = '当前无法发起通话';
      return;
    }
    var isFriend = false;
    for (var i = 0; i < friends.length; i++) {
      if (friends[i]['user_id'] == peerId) {
        isFriend = true;
        break;
      }
    }
    if (!isFriend) {
      callStatus.value = '只能呼叫已添加的好友';
      return;
    }
    if (callState.value != 'idle') {
      callStatus.value = '当前已有通话';
      return;
    }

    try {
      _callIceServers = await _requestIceServers();
    } catch (error) {
      debugPrint('[TURN] 发起通话前获取配置失败：$error');
      callStatus.value = '获取 TURN 配置失败：$error';
      status.value = callStatus.value;
      return;
    }
    if (!connected.value || callState.value != 'idle') return;

    final id = _newCallId();
    _activeCallId = id;
    callPeerId.value = peerId;
    callMedia.value = video ? 'video' : 'audio';
    callState.value = 'outgoing';
    callStatus.value = '正在呼叫…';
    _ws?.sendJson({
      'type': 'call_invite',
      'call_id': id,
      'callee_id': peerId,
      'media': callMedia.value,
    });
    unawaited(_startOutgoingRing(id, video: video));
  }

  Future<void> acceptIncomingCall() async {
    final id = _activeCallId;
    if (id == null || callState.value != 'incoming') return;
    _stopIncomingAlert();
    try {
      _callIceServers = await _requestIceServers();
    } catch (error) {
      debugPrint('[TURN] 接听来电前获取配置失败：$error');
      final message = '获取 TURN 配置失败：$error';
      status.value = message;
      callStatus.value = message;
      _ws?.sendJson({'type': 'call_reject', 'call_id': id});
      await _finishCall();
      return;
    }
    try {
      if (_activeCallId != id || callState.value != 'incoming') return;
      final service = _createCallService(id);
      await service.acceptIncoming(video: callMedia.value == 'video');
      await service.setMicrophoneEnabled(callMicrophoneEnabled.value);
      await service.setCameraEnabled(callCameraEnabled.value);
      callState.value = 'connecting';
      callStatus.value = '正在连接…';
      _ws?.sendJson({'type': 'call_accept', 'call_id': id});
      _armCallSetupTimeout(id);
    } catch (error) {
      final message = '无法启用麦克风或摄像头：$error';
      status.value = message;
      callStatus.value = message;
      _ws?.sendJson({'type': 'call_reject', 'call_id': id});
      await _finishCall();
    }
  }

  void rejectIncomingCall() {
    final id = _activeCallId;
    if (id == null) return;
    _ws?.sendJson({'type': 'call_reject', 'call_id': id});
    unawaited(_finishCall());
  }

  void hangupCall() {
    final id = _activeCallId;
    if (id != null) {
      _ws?.sendJson({'type': 'call_hangup', 'call_id': id});
    }
    unawaited(_finishCall());
  }

  WebRtcCallService _createCallService(String callId) {
    final existing = _callService;
    if (existing != null) return existing;
    late final WebRtcCallService service;
    service = WebRtcCallService(
      preferredCameraDeviceId: preferredCameraDeviceId,
      iceServers: _callIceServers ??
          (throw StateError('创建 PeerConnection 前尚未获取 TURN 配置')),
      onChanged: () {
        // A previous call may finish asynchronously after a new call starts.
        // Ignore callbacks unless this exact service still owns the active call.
        if (_activeCallId != callId || !identical(_callService, service)) {
          return;
        }
        final state = service.connectionState.toLowerCase();
        debugPrint('Call controller observed peer state=$state');
        if (state == 'connected' || state == 'completed') {
          _callDisconnectTimer?.cancel();
          _callDisconnectTimer = null;
          callState.value = 'connected';
          callStatus.value = '通话已连接';
        } else if (state == 'disconnected') {
          // "disconnected" contains the substring "connected". Match exact
          // states so a transient outage is never mistaken for success.
          callStatus.value = '网络暂时中断，正在尝试恢复…';
          _callDisconnectTimer?.cancel();
          _callDisconnectTimer = Timer(const Duration(seconds: 12), () {
            final latest = _callService?.connectionState.toLowerCase() ?? '';
            if (latest == 'disconnected' && callState.value != 'idle') {
              status.value = '网络中断，通话已结束';
              hangupCall();
            }
          });
        } else if (state == 'failed') {
          callStatus.value = '媒体连接暂时失败，正在等待网络恢复…';
          _callDisconnectTimer?.cancel();
          _callDisconnectTimer = Timer(const Duration(seconds: 12), () {
            final latest = _callService?.connectionState.toLowerCase() ?? '';
            if (latest == 'failed' && callState.value != 'idle') {
              status.value = '通话连接失败，请重试';
              hangupCall();
            }
          });
        } else if (state == 'closed') {
          _callDisconnectTimer?.cancel();
          _callDisconnectTimer = null;
          if (callState.value != 'idle') {
            status.value = '通话连接已关闭';
            hangupCall();
          }
        } else if (callState.value == 'connecting') {
          callStatus.value = '通话媒体连接中…';
        }
      },
      onSignal: (type, payload) {
        if (_activeCallId != callId || !connected.value) return;
        _ws?.sendJson({
          'type': 'call_signal',
          'call_id': callId,
          'signal_type': type,
          'payload': payload,
        });
      },
      onError: (error) {
        if (_activeCallId != callId || !identical(_callService, service)) {
          return;
        }
        callStatus.value = '通话媒体错误：$error';
      },
    );
    _callService = service;
    return service;
  }

  Future<void> _startOutgoingMedia() async {
    final id = _activeCallId;
    if (id == null) return;
    try {
      final service = _createCallService(id);
      await service.startOutgoing(video: callMedia.value == 'video');
      // Controls can be toggled while the caller is still ringing, before
      // getUserMedia has created the tracks. Apply their chosen state now.
      await service.setMicrophoneEnabled(callMicrophoneEnabled.value);
      await service.setCameraEnabled(callCameraEnabled.value);
      if (callState.value != 'connected') {
        callState.value = 'connecting';
        callStatus.value = '正在建立通话连接…';
        _armCallSetupTimeout(id);
      }
    } catch (error) {
      final message = '无法启动麦克风或摄像头：$error';
      status.value = message;
      callStatus.value = message;
      hangupCall();
    }
  }

  Future<void> _handleCallSignal(Map<String, dynamic> data) async {
    final id = data['call_id']?.toString() ?? '';
    final type = data['signal_type']?.toString() ?? '';
    final payload = data['payload'];
    if (id != _activeCallId || payload is! Map) return;
    final service = _callService;
    if (service == null) {
      callStatus.value = '收到媒体信令，但本地通话尚未准备好';
      debugPrint('Call signal dropped because media service is not ready: $type');
      return;
    }
    try {
      await service.handleSignal(type, Map<String, dynamic>.from(payload));
    } catch (error) {
      final message = '处理通话信令失败（$type）：$error';
      debugPrint(message);
      status.value = message;
      callStatus.value = message;
      // SDP/PeerConnection failures are fatal. ICE candidate failures are
      // handled inside WebRtcCallService and do not reach this branch.
      if (type == 'offer' || type == 'answer') {
        hangupCall();
      }
    }
  }

  void _armCallSetupTimeout(String callId) {
    _callDisconnectTimer?.cancel();
    _callDisconnectTimer = Timer(const Duration(seconds: 35), () {
      if (_activeCallId != callId || callState.value == 'idle' ||
          callState.value == 'connected') {
        return;
      }
      final state = _callService?.connectionState.toLowerCase() ?? '';
      if (state != 'connected' && state != 'completed') {
        status.value = '媒体连接超时，请检查网络或 TURN 配置后重试';
        hangupCall();
      }
    });
  }

  Future<void> _finishCall() async {
    await _stopOutgoingRing();
    _callDisconnectTimer?.cancel();
    _callDisconnectTimer = null;
    final service = _callService;
    _callService = null;
    if (service != null) {
      try {
        await service.close();
      } catch (error) {
        debugPrint('释放通话媒体资源失败：$error');
      }
    }
    _activeCallId = null;
    _callIceServers = null;
    callMicrophoneEnabled.value = true;
    callCameraEnabled.value = true;
    _stopIncomingAlert();
    callState.value = 'idle';
    callPeerId.value = '';
    callMedia.value = 'audio';
    callStatus.value = '';
  }

  void selectFriend(String friendId) {
    // 打开私聊即代表会话重新活跃：从消息列表隐藏的好友会话应立即恢复显示。
    // 公共群和私有群不参与好友会话恢复。
    if (friendId.isNotEmpty &&
        friendId != groupPeerId &&
        !friendId.startsWith('grp_')) {
      _restoreConversationLocally(friendId);
    }
    if (selectedFriend.value == friendId) return;
    final generation = ++_selectionGeneration;
    selectedFriend.value = friendId;
    messages.clear();
    _historyCursor = null;
    historyHasMore.value = false;
    historyLoading.value = false;
    _loadingOlderHistory = false;
    _localHasMore = false;
    _serverHasMore = false;

    // 打开任何会话时清零未读（私聊、私有群和公共群）。
    if (unread.value.containsKey(friendId)) {
      final next = Map<String, int>.from(unread.value);
      next.remove(friendId);
      unread.value = next;
    }

    unawaited(_openLocalHistory(friendId, generation));
    _requestHistory();
  }

  Future<void> _openLocalHistory(String peer, int generation) async {
    try {
      final page = await _localMessages.page(username.value, peer, limit: _pageSize + 1);
      if (generation != _selectionGeneration || selectedFriend.value != peer) return;
      _localHasMore = page.length > _pageSize;
      _mergeUniqueMessages(page.length > _pageSize ? page.sublist(1) : page, prepend: true);
      historyHasMore.value = _localHasMore || _serverHasMore;
    } catch (e) {
      debugPrint('本地历史读取失败：$e');
    }
  }

  void _requestHistory({Map<String, dynamic>? cursor}) {
    if (!connected.value) return;
    final friendId = selectedFriend.value;
    final data = <String, dynamic>{'type': 'history'};
    if (friendId == groupPeerId) {
      data['room'] = 'group';
    } else if (friendId.startsWith('grp_')) {
      data['room'] = 'private_group';
      data['group_id'] = friendId;
    } else {
      data['friend_id'] = friendId;
    }
    if (cursor != null) data['cursor'] = cursor;
    _ws?.sendJson(data);
  }

  /// 在聊天列表顶部加载更早的消息。
  Future<void> loadOlderHistory() async {
    if (historyLoading.value) return;
    final peer = selectedFriend.value;
    final generation = _selectionGeneration;
    historyLoading.value = true;
    try {
      final current = messages.value.where((m) => m.peerId == peer).toList();
      final before = current.isEmpty ? null : current.first.timestamp;
      if (_localHasMore && before != null) {
        final page = await _localMessages.page(username.value, peer, before: before, limit: _pageSize + 1);
        if (generation != _selectionGeneration) return;
        _localHasMore = page.length > _pageSize;
        _mergeUniqueMessages(page.length > _pageSize ? page.sublist(1) : page, prepend: true);
        historyHasMore.value = _localHasMore || _serverHasMore;
      } else if (_serverHasMore && connected.value && _historyCursor != null) {
        _loadingOlderHistory = true;
        _requestHistory(cursor: _historyCursor);
        return;
      } else {
        historyHasMore.value = false;
      }
    } catch (e) {
      debugPrint('加载历史失败：$e');
    } finally {
      if (generation == _selectionGeneration && !_loadingOlderHistory) historyLoading.value = false;
    }
  }

  /// 选择公共群聊
  void selectGroup() {
    selectFriend(groupPeerId);
  }

  void _upsertOnlineUser(String userId, String nick, {bool online = true}) {
    if (userId == username.value) return;
    for (var i = 0; i < onlineUsers.length; i++) {
      if (onlineUsers[i]['user_id'] == userId) {
        onlineUsers[i] = {
          ...onlineUsers[i],
          'nickname': nick.isNotEmpty ? nick : onlineUsers[i]['nickname'],
          'online': online,
        };
        return;
      }
    }
    if (online) {
      onlineUsers.add({
        'user_id': userId,
        'nickname': nick.isNotEmpty ? nick : userId,
        'online': true,
      });
    }
    final updatedFriends = friends.map((friend) {
      if (friend['user_id'] != userId) return friend;
      return {
        ...friend,
        if (nick.isNotEmpty) 'nickname': nick,
        'online': online,
      };
    }).toList();
    friends
      ..clear()
      ..addAll(updatedFriends);
  }

  void _removeOnlineUser(String userId) {
    onlineUsers.removeWhere((u) => u['user_id'] == userId);
    final updatedFriends = friends.map((friend) {
      return {
        ...friend,
        if (friend['user_id'] == userId) 'online': false,
      };
    }).toList();
    friends
      ..clear()
      ..addAll(updatedFriends);
  }

  String _localMessageKey(ChatMessage message) {
    final id = message.messageId?.trim() ?? '';
    if (id.isNotEmpty) return 'id:$id';
    final fallback = jsonEncode([
      message.from, message.to, message.peerId,
      message.timestamp, message.message,
    ]);
    return 'local:${base64UrlEncode(utf8.encode(fallback))}';
  }

  Future<void> _loadLocalDeletedMessages() async {
    final owner = username.value;
    _localDeletionOwner = owner;
    _locallyDeletedMessageKeys.clear();
    if (owner.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    if (_localDeletionOwner != owner) return;
    _locallyDeletedMessageKeys.addAll(
      preferences.getStringList('groupim.deleted_messages.$owner') ?? const [],
    );
  }

  Future<void> _loadLocallyHiddenConversations() async {
    final owner = username.value;
    hiddenConversationIds.clear();
    if (owner.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    if (username.value != owner) return;
    final currentHidden = preferences.getStringList(
      'groupim.hidden_conversations.$owner',
    ) ?? const <String>[];
    final legacyHidden = preferences.getStringList(
      'groupim.hidden_friends.$owner',
    ) ?? const <String>[];
    hiddenConversationIds.addAll(
      currentHidden.followedBy(legacyHidden).toSet(),
    );
    // Migrate the old key once. Leaving it behind would resurrect a restored
    // conversation on the next login because the loader reads both keys.
    if (legacyHidden.isNotEmpty) {
      await preferences.setStringList(
        'groupim.hidden_conversations.$owner',
        hiddenConversationIds.value.toList(growable: false),
      );
      await preferences.remove('groupim.hidden_friends.$owner');
    }
  }

  Future<void> _loadLocalConversationIndex() async {
    final owner = username.value;
    final stored = await _conversationStore.loadConversationIds(owner);
    if (username.value != owner) return;
    final prefs = await SharedPreferences.getInstance();
    final archived = prefs.getStringList('groupim.exited_groups.$owner') ?? const <String>[];
    exitedGroups.value = archived.map((row) => Map<String, dynamic>.from(jsonDecode(row) as Map)).toList();
    _hasLocalConversationIndex = stored != null;
    conversationIds
      ..clear()
      ..addAll(stored ?? const []);
  }

  Future<void> _saveExitedGroups() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('groupim.exited_groups.${username.value}',
      exitedGroups.value.map(jsonEncode).toList());
  }

  bool isExitedGroup(String id) => exitedGroups.value.any((g) => g['group_id'] == id);

  List<Map<String, dynamic>> get conversationFriends {
    final byId = <String, Map<String, dynamic>>{
      for (final friend in friends.value)
        if ((friend['user_id']?.toString() ?? '').isNotEmpty)
          friend['user_id'].toString(): friend,
    };
    return conversationIds
        .where((id) => !hiddenConversationIds.contains(id))
        .map((id) => byId[id] ?? {
              'user_id': id,
              'nickname': id,
              'online': false,
            })
        .toList(growable: false);
  }

  Future<void> _syncConversationIndexWithFriends() async {
    final owner = username.value;
    if (owner.isEmpty) return;
    final serverFriendIds = friends
        .map((friend) => friend['user_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty && id != owner)
        .toSet();
    final previousIds = conversationIds.value.toList(growable: false);

    if (_hasLocalConversationIndex != true) {
      // One-time migration: preserve the previous UI behaviour for existing
      // accounts by showing their current friends as initial conversations.
      conversationIds
        ..clear()
        ..addAll(serverFriendIds.where((id) => !hiddenConversationIds.contains(id)));
    } else {
      // The server remains authoritative for friendship. A removed/deleted
      // friend is pruned, while ordinary local conversation deletion is not
      // sent to the server and therefore cannot affect another device.
      conversationIds.removeWhere(
        (id) => !serverFriendIds.contains(id) || hiddenConversationIds.contains(id),
      );
    }
    _hasLocalConversationIndex = true;
    final removedIds = previousIds
        .where((id) => !conversationIds.contains(id))
        .toList(growable: false);
    if (removedIds.isNotEmpty) {
      final latest = Map<String, ChatMessage>.from(conversationLastMessages.value);
      for (final id in removedIds) {
        latest.remove(id);
        await _conversationStore.removeLastMessage(owner, id);
      }
      conversationLastMessages.value = latest;
    }
    await _conversationStore.saveConversationIds(owner, conversationIds.value);
  }

  Future<void> _loadLocalConversationLastMessages() async {
    final owner = username.value;
    if (owner.isEmpty) return;
    final loaded = await _conversationStore.loadLastMessages(owner);
    if (username.value != owner) return;
    for (final hiddenId in hiddenConversationIds.value) {
      loaded.remove(hiddenId);
    }
    conversationLastMessages.value = loaded;
  }

  bool isConversationHidden(String friendId) => hiddenConversationIds.contains(friendId);

  /// Opening or sending/receiving a direct conversation makes it visible on
  /// this device. It never changes the friendship or another device's list.
  void _restoreConversationLocally(String friendId) {
    final owner = username.value;
    final id = friendId.trim();
    if (owner.isEmpty || id.isEmpty) return;

    if (hiddenConversationIds.contains(id)) {
      hiddenConversationIds.remove(id);
      unawaited(SharedPreferences.getInstance().then((preferences) async {
        if (username.value != owner) return;
        await preferences.setStringList(
          'groupim.hidden_conversations.$owner',
          hiddenConversationIds.value.toList(growable: false),
        );
      }));
    }

    if (!conversationIds.contains(id)) {
      conversationIds.add(id);
      _hasLocalConversationIndex = true;
      unawaited(_conversationStore.saveConversationIds(owner, conversationIds.value));
    }
  }

  /// Hide a conversation from this account's message list; keep the contact and friendship.
  Future<void> hideConversationLocally(String friendId) async {
    final owner = username.value;
    final id = friendId.trim();
    if (owner.isEmpty || id.isEmpty || hiddenConversationIds.contains(id)) return;
    hiddenConversationIds.add(id);
    conversationIds.remove(id);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setStringList(
      'groupim.hidden_conversations.$owner',
      hiddenConversationIds.value.toList(growable: false),
    );
    await _conversationStore.removeConversation(owner, id);
    final current = Map<String, ChatMessage>.from(conversationLastMessages.value);
    current.remove(id);
    conversationLastMessages.value = current;
    if (selectedFriend.value == id) selectGroup();
  }

  Future<void> deleteMessageLocally(ChatMessage message) async {
    final owner = username.value;
    if (owner.isEmpty || owner != _localDeletionOwner) return;
    final key = _localMessageKey(message);
    if (!_locallyDeletedMessageKeys.add(key)) return;
    final preferences = await SharedPreferences.getInstance();
    final storageKey = 'groupim.deleted_messages.$owner';
    await preferences.setStringList(
      storageKey, _locallyDeletedMessageKeys.toList(growable: false),
    );
    messages.removeWhere((item) => _localMessageKey(item) == key);
    await _localMessages.delete(owner, message);

    final current = Map<String, ChatMessage>.from(conversationLastMessages.value);
    if (_localMessageKey(current[message.peerId] ?? message) == key) {
      ChatMessage? latest;
      for (final item in messages.value) {
        if (item.peerId == message.peerId &&
            (latest == null || item.timestamp >= latest.timestamp)) {
          latest = item;
        }
      }
      if (latest == null) {
        current.remove(message.peerId);
      } else {
        current[message.peerId] = latest;
      }
      conversationLastMessages.value = current;
      if (latest == null) {
        await _conversationStore.removeLastMessage(owner, message.peerId);
      } else {
        await _conversationStore.saveLastMessage(owner, latest);
      }
    }
  }

  void _rememberLastMessage(ChatMessage message) {
    if (_locallyDeletedMessageKeys.contains(_localMessageKey(message))) return;
    final current = conversationLastMessages.value;
    final previous = current[message.peerId];
    if (previous == null || message.timestamp >= previous.timestamp) {
      conversationLastMessages.value = {
        ...current,
        message.peerId: message,
      };
      final owner = username.value;
      if (owner.isNotEmpty) {
        unawaited(_conversationStore.saveLastMessage(owner, message));
      }
    }
  }

  void _incUnread(String peerId) {
    if (peerId.isEmpty || peerId == username.value) return;
    if (selectedFriend.value == peerId) return; // 正在看这个会话，不算未读
    final next = Map<String, int>.from(unread.value);
    next[peerId] = (next[peerId] ?? 0) + 1;
    unread.value = next;
  }

  void _mergeUniqueMessages(
    Iterable<ChatMessage> incoming, {
    bool prepend = false,
  }) {
    final peer = selectedFriend.value;
    final current = List<ChatMessage>.from(messages.value);
    final combined = prepend
        ? [...incoming, ...current]
        : [...current, ...incoming];
    final seen = <String>{};
    final unique = <ChatMessage>[];
    for (final item in combined) {
      if (item.peerId != peer || _locallyDeletedMessageKeys.contains(_localMessageKey(item))) continue;
      final key = item.messageId?.isNotEmpty == true
          ? item.messageId!
          : '${item.from}|${item.to}|${item.timestamp}|${item.message}';
      if (seen.add(key)) unique.add(item);
    }
    unique.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final bounded = unique.length <= _maxVisibleMessages ? unique :
        prepend ? unique.take(_maxVisibleMessages).toList() : unique.sublist(unique.length - _maxVisibleMessages);
    messages
      ..clear()
      ..addAll(bounded);
  }

  void _attachServerMessageId(Map<String, dynamic> data) {
    final messageId = data['message_id']?.toString() ?? '';
    final to = data['to']?.toString() ?? '';
    final serverTimestamp = data['timestamp'];
    if (messageId.isEmpty || to.isEmpty || serverTimestamp is! int) return;

    // Match the newest optimistic local echo for this recipient. The server
    // timestamp is assigned after the request reaches the server.
    for (var i = messages.length - 1; i >= 0; i--) {
      final item = messages[i];
      if (item.from == username.value &&
          item.to == to &&
          item.messageId == null &&
          (item.timestamp - serverTimestamp).abs() <= 120000) {
        messages[i] = ChatMessage(
          from: item.from,
          to: item.to,
          peerId: item.peerId,
          message: item.message,
          timestamp: serverTimestamp,
          messageId: messageId,
        );
        return;
      }
    }
  }

  void _onMessage(dynamic raw) {
    try {
      if (raw is! String) return;

      final data = jsonDecode(raw) as Map<String, dynamic>;

      switch (data['type']) {
        case 'rtc_ice_config':
          final requestId = data['request_id']?.toString() ?? '';
          final pending = _pendingIceConfigRequests[requestId];
          final servers = data['ice_servers'];
          debugPrint('[TURN] 收到配置响应，requestId=$requestId，matched=${pending != null}，serverCount=${servers is List ? servers.length : 0}');
          if (pending != null && !pending.isCompleted) {
            pending.complete(data);
          } else {
            debugPrint('[TURN] 忽略未匹配或已完成的配置响应，requestId=$requestId');
          }
          break;

        case 'call_invite':
          if (callState.value != 'idle') {
            final callId = data['call_id']?.toString() ?? '';
            if (callId.isNotEmpty) {
              _ws?.sendJson({'type': 'call_reject', 'call_id': callId});
            }
            break;
          }
          _activeCallId = data['call_id']?.toString();
          callPeerId.value = data['from_user_id']?.toString() ?? '';
          callMedia.value = data['media']?.toString() == 'video'
              ? 'video' : 'audio';
          callState.value = 'incoming';
          _startIncomingAlert();
          callStatus.value = callMedia.value == 'video'
              ? '收到视频通话邀请' : '收到语音通话邀请';
          break;

        case 'call_invite_sent':
          callStatus.value = '正在等待好友接听…';
          break;

        case 'call_accepted':
          unawaited(_stopOutgoingRing());
          callState.value = 'connecting';
          callStatus.value = '好友已接听，正在建立媒体连接…';
          unawaited(_startOutgoingMedia());
          break;

        case 'call_accept_ok':
          unawaited(_stopOutgoingRing());
          callState.value = 'connecting';
          callStatus.value = '正在连接…';
          break;

        case 'call_taken':
          if (data['call_id']?.toString() == _activeCallId) {
            status.value = '此账号已在另一台设备接听';
            unawaited(_finishCall());
          }
          break;

        case 'call_rejected_elsewhere':
          if (data['call_id']?.toString() == _activeCallId) {
            status.value = '来电已在另一台设备拒绝';
            unawaited(_finishCall());
          }
          break;

        case 'call_signal':
          // Preserve WebSocket arrival order: SDP must be applied before
          // later ICE candidates are drained, even when native calls await.
          _callSignalQueue = _callSignalQueue.then(
            (_) => _handleCallSignal(data),
          );
          break;

        case 'call_rejected':
          status.value = '对方已拒绝通话';
          unawaited(_finishCall());
          break;

        case 'call_timeout':
          status.value = '无人接听，通话已结束';
          unawaited(_finishCall());
          break;

        case 'call_hangup':
        case 'call_peer_disconnected':
          status.value = '对方已结束通话';
          unawaited(_finishCall());
          break;

        case 'call_hangup_ok':
          unawaited(_finishCall());
          break;

        case 'call_failed':
          final message = data['msg']?.toString() ?? '通话操作失败';
          status.value = message;
          callStatus.value = message;
          unawaited(_finishCall());
          break;

        case 'welcome':
          connected.value = true;
          status.value = '连接成功';
          requestOnlineList();
          requestPrivateGroups();
          requestGroupInvites();
          break;

        case 'profile':
        case 'profile_updated':
          final nextProfile = Map<String, dynamic>.from(data)
            ..remove('type');
          if (nextProfile['user_id']?.toString() == username.value) {
            profile.value = nextProfile;
            final nextNickname = nextProfile['nickname']?.toString() ?? '';
            if (nextNickname.isNotEmpty) nickname.value = nextNickname;
            if (data['type'] == 'profile_updated') {
              final pending = _profileSaveCompleter;
              if (pending != null && !pending.isCompleted) pending.complete();
            }
          } else {
            for (var i = 0; i < friends.length; i++) {
              if (friends[i]['user_id'] == nextProfile['user_id']) {
                friends[i] = {...friends[i], ...nextProfile};
                break;
              }
            }
            for (var i = 0; i < publicGroupMembers.length; i++) {
              if (publicGroupMembers[i]['user_id'] == nextProfile['user_id']) {
                publicGroupMembers[i] = {...publicGroupMembers[i], ...nextProfile};
              }
            }
            for (var i = 0; i < groupMemberRows.length; i++) {
              if (groupMemberRows[i]['user_id'] == nextProfile['user_id']) {
                groupMemberRows[i] = {...groupMemberRows[i], ...nextProfile};
              }
            }
          }
          break;

        case 'friend_list':
          friends
            ..clear()
            ..addAll((data['friends'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map))
                .where((friend) =>
                    (friend['user_id']?.toString() ?? '').isNotEmpty &&
                    friend['user_id']?.toString() != username.value));
          onlineUsers
            ..clear()
            ..addAll(friends.where((friend) => friend['online'] == true));
          unawaited(_syncConversationIndexWithFriends());
          if (selectedFriend.value.isEmpty) {
            selectGroup();
          }
          break;

        case 'public_group_info':
          publicGroupName.value = (data['name'] ?? '公共群聊').toString();
          publicGroupAnnouncement.value = (data['announcement'] ?? '').toString();
          break;
        case 'public_group_members':
          publicGroupMembers
            ..clear()
            ..addAll((data['users'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)));
          publicGroupMembersLoading.value = false;
          break;

        case 'online_list':
          // 在线状态缓存仅服务于好友状态更新；界面联系人以 friend_list 为准。
          onlineUsers
            ..clear()
            ..addAll((data['users'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)));
          final updatedFriends = friends.map((friend) {
            var isOnline = false;
            for (var i = 0; i < onlineUsers.length; i++) {
              if (onlineUsers[i]['user_id'] == friend['user_id']) {
                isOnline = true;
                break;
              }
            }
            return {
              ...friend,
              'online': isOnline,
            };
          }).toList();
          friends
            ..clear()
            ..addAll(updatedFriends);
          break;

        case 'friend_requests':
          pendingRequests.clear();
          final requests = data['requests'] as List? ?? [];
          for (final item in requests) {
            pendingRequests.add(Map<String, dynamic>.from(item as Map));
          }
          break;

        case 'friend_request_received':
          // Refresh the contacts badge without posting a global status message.
          requestFriendRequests();
          break;

        case 'friend_search_result':
          final requestId = data['request_id']?.toString() ?? '';
          final pending = _friendSearches[requestId];
          if (pending != null && !pending.isCompleted) {
            final user = data['user'];
            if (user is Map) {
              pending.complete(Map<String, dynamic>.from(user));
            } else {
              pending.completeError(Exception(data['msg']?.toString() ?? '未找到该用户'));
            }
          }
          break;

        case 'friend_request_sent':
          final ack = _friendRequestAck;
          if (ack != null && !ack.isCompleted) ack.complete();
          status.value = '好友申请已发送';
          break;

        case 'friend_added':
          final friendId = data['user_id']?.toString() ?? '';
          pendingRequests.removeWhere((item) => item['user_id'] == friendId);
          // Optimistically expose the newly accepted contact. The following
          // friend_list response replaces this placeholder with server data.
          var alreadyFriend = false;
          for (var i = 0; i < friends.length; i++) {
            if (friends[i]['user_id'] == friendId) {
              alreadyFriend = true;
              break;
            }
          }
          if (friendId.isNotEmpty && !alreadyFriend) {
            friends.add({
              'user_id': friendId,
              'nickname': friendId,
              'online': false,
            });
          }
          status.value = '好友关系已建立';
          requestOnlineList();
          break;

        case 'friend_rejected':
          final rejectedId = data['user_id']?.toString() ?? '';
          pendingRequests.removeWhere((item) => item['user_id'] == rejectedId);
          status.value = '已拒绝好友申请';
          break;

        case 'group_list':
          exitedGroups.removeWhere((g) => (data['groups'] as List? ?? []).any((row) => row['group_id'] == g['group_id']));
          unawaited(_saveExitedGroups());
          privateGroups
            ..clear()
            ..addAll((data['groups'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)));
          break;

        case 'group_invite_list':
          groupInvites
            ..clear()
            ..addAll((data['invites'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)));
          break;

        case 'group_invite_received':
          requestGroupInvites();
          status.value = '收到新的群组邀请';
          break;

        case 'group_created':
          final groupId = data['group_id']?.toString() ?? '';
          status.value = '私有群组已创建';
          requestPrivateGroups();
          if (groupId.isNotEmpty) selectFriend(groupId);
          break;

        case 'group_joined':
          final groupId = data['group_id']?.toString() ?? '';
          groupInvites.removeWhere((item) => item['group_id'] == groupId);
          requestPrivateGroups();
          selectFriend(groupId);
          status.value = '已加入私有群组';
          break;

        case 'group_left':
          final groupId = data['group_id']?.toString() ?? '';
          final archived = privateGroups.value.where((item) => item['group_id'] == groupId).toList();
          if (archived.isNotEmpty && !isExitedGroup(groupId)) {
            exitedGroups.add(Map<String, dynamic>.from(archived.first));
            unawaited(_saveExitedGroups());
          }
          privateGroups.removeWhere((item) => item['group_id'] == groupId);
          if (selectedFriend.value == groupId) selectGroup();
          requestPrivateGroups();
          status.value = '已退出私有群组';
          break;

        case 'group_invited':
          requestPrivateGroups();
          status.value = '已加入私有群聊';
          break;

        case 'group_member_removed':
        case 'group_role_updated':
          requestPrivateGroups();
          requestGroupMembers(data['group_id']?.toString() ?? '');
          break;

        case 'group_removed':
          final removedGroupId = data['group_id']?.toString() ?? '';
          privateGroups.removeWhere((g) => g['group_id'] == removedGroupId);
          if (selectedFriend.value == removedGroupId) selectGroup();
          requestPrivateGroups();
          status.value = '你已被移出群组';
          break;

        case 'group_role_changed':
          requestPrivateGroups();
          requestGroupMembers(data['group_id']?.toString() ?? '');
          status.value = '你的群组角色已更新';
          break;

        case 'group_members':
          groupMembersGroupId.value = data['group_id']?.toString() ?? '';
          groupMemberRows
            ..clear()
            ..addAll((data['members'] as List? ?? [])
                .map((item) => Map<String, dynamic>.from(item as Map)));
          break;

        case 'group_owner_transferred':
          status.value = '群主身份已转让';
          requestPrivateGroups();
          requestGroupMembers(data['group_id']?.toString() ?? '');
          break;

        case 'user_online':
        case 'friend_online':
          _upsertOnlineUser(
            data['user_id']?.toString() ?? '',
            data['nickname']?.toString() ?? '',
            online: true,
          );
          break;

        case 'user_offline':
        case 'friend_offline':
          _removeOnlineUser(data['user_id']?.toString() ?? '');
          break;

        case 'chat':
          final from = (data['from'] ?? '').toString();
          final to = (data['to'] ?? '').toString();
          final room = (data['room'] ?? '').toString();
          final isPrivateGroup = room == 'private_group';
          final isPublicGroup = room == 'group' || to == groupPeerId;
          final isGroup = isPrivateGroup || isPublicGroup;

          final peerId = isPrivateGroup
              ? (data['group_id'] ?? to).toString()
              : isPublicGroup
                  ? groupPeerId
                  : (from == username.value ? to : from);

          // 收到好友的新私聊消息也视为会话重新活跃，恢复到左侧消息列表。
          if (!isGroup && from != username.value && peerId.isNotEmpty) {
            _restoreConversationLocally(peerId);
          }

          final messageId = data['message_id']?.toString();
          final incomingMessage = ChatMessage(
            from: from,
            to: to,
            peerId: peerId,
            message: (data['message'] ?? '').toString(),
            timestamp: (data['timestamp'] ?? 0) as int,
            messageId: messageId,
          );
          unawaited(_localMessages.save(username.value, [incomingMessage]));
          if (selectedFriend.value == peerId) _mergeUniqueMessages([incomingMessage]);
          _rememberLastMessage(incomingMessage);

          // Direct and group messages remain pending until this device ACKs.
          // Repeated ACKs are safe if the previous acknowledgement was lost.
          final shouldAckDirect =
              room == 'direct' && to == username.value;
          final shouldAckGroup =
              room == 'group' || room == 'private_group';
          if ((shouldAckDirect || shouldAckGroup) &&
              messageId != null &&
              messageId.isNotEmpty) {
            _ws?.sendJson({
              'type': 'message_ack',
              'room': room,
              'message_id': messageId,
              if (data['delivery_seq'] is int)
                'delivery_seq': data['delivery_seq'],
            });
          }

          // 所有会话（私聊、私有群、公共群）都维护未读数。
          if (from != username.value) {
            _incUnread(peerId);
            if (!isGroup && selectedFriend.value != peerId) {
              String who = from;
              for (var i = 0; i < onlineUsers.length; i++) {
                final user = onlineUsers[i];
                if (user['user_id']?.toString() == from) {
                  who = (user['nickname'] ?? from).toString();
                  break;
                }
              }
              status.value = '$who 发来私聊消息';
            }
          }
          break;

        case 'history':
          final list = data['messages'] as List? ?? [];
          final room = (data['room'] ?? '').toString();
          final isGroupHistory = room == 'group' || room == 'private_group';
          final groupHistoryId = room == 'private_group'
              ? (data['group_id'] ?? '').toString()
              : groupPeerId;
          final responsePeer = room == 'group' ? groupPeerId : room == 'private_group'
              ? groupHistoryId : (data['friend_id'] ?? '').toString();
          if (responsePeer.isEmpty || responsePeer != selectedFriend.value) break;
          final olderMessages = <ChatMessage>[];

          for (final item in list) {
            final row = Map<String, dynamic>.from(item as Map);
            final from = row['from'].toString();
            final to = row['to'].toString();
            final peerId = room == 'private_group'
                ? groupHistoryId
                : isGroupHistory || to == groupPeerId
                    ? groupPeerId
                    : (from == username.value ? to : from);

            olderMessages.add(ChatMessage(
              from: from,
              to: to,
              peerId: peerId,
              message: row['message'].toString(),
              timestamp: (row['timestamp'] ?? 0) as int,
              messageId: row['message_id']?.toString(),
            ));
          }

          for (final message in olderMessages) {
            _rememberLastMessage(message);
          }
          unawaited(_localMessages.save(username.value, olderMessages));
          _mergeUniqueMessages(olderMessages, prepend: _loadingOlderHistory);
          _historyCursor = data['next_cursor'] is Map
              ? Map<String, dynamic>.from(data['next_cursor'] as Map)
              : null;
          _serverHasMore = data['has_more'] == true;
          _localHasMore = _localHasMore || olderMessages.length > _pageSize;
          historyHasMore.value = _localHasMore || _serverHasMore;
          historyLoading.value = false;
          _loadingOlderHistory = false;
          break;

        case 'chat_sent':
          _attachServerMessageId(data);
          status.value = '消息已发送';
          break;

        case 'chat_queued':
          _attachServerMessageId(data);
          status.value = '对方当前离线，消息已保存';
          break;

        case 'error':
          final profileSave = _profileSaveCompleter;
          if (profileSave != null && !profileSave.isCompleted) {
            profileSave.completeError(StateError(data['msg']?.toString() ?? '个人资料保存失败'));
          }
          final friendAck = _friendRequestAck;
          if (friendAck != null && !friendAck.isCompleted) {
            friendAck.completeError(Exception(data['msg']?.toString() ?? '发送失败'));
          }
          final requestId = data['request_id']?.toString() ?? '';
          final pending = _pendingIceConfigRequests[requestId];
          if (requestId.isNotEmpty) {
            debugPrint('[TURN] 收到服务端 error，requestId=$requestId，matched=${pending != null}，message=${data['msg']}');
          }
          if (pending != null && !pending.isCompleted) {
            pending.completeError(
              StateError(data['msg']?.toString() ?? '获取 TURN 配置失败'),
            );
          } else {
            status.value = data['msg']?.toString() ?? '消息错误';
          }
          break;
      }
    } catch (e) {
      debugPrint('消息解析失败：$e');
    }
  }

  void sendMessage(String text) {
    if (isExitedGroup(selectedFriend.value)) return;
    final content = text.trim();
    if (content.isEmpty) return;
    _sendContent(content);
  }

  /// 发送一条消息（文本或 [img]/[video] 标记），并在本地回显
  bool _sendContent(String content) {
    if (!connected.value) {
      status.value = 'WebSocket 尚未连接';
      return false;
    }

    final friendId = selectedFriend.value;
    if (friendId.isEmpty) {
      status.value = '请先从右侧选择聊天对象（公共群聊或用户）';
      return false;
    }

    final isPublicGroup = friendId == groupPeerId;
    if (!isPublicGroup && !friendId.startsWith('grp_')) {
      _restoreConversationLocally(friendId);
    }
    if (isPublicGroup) {
      _ws?.sendJson({'type': 'chat', 'message': content});
    } else {
      // 私聊和私有群组均由服务端按会话成员权限校验。
      _ws?.sendJson({'type': 'chat', 'to': friendId, 'message': content});
    }

    // 本地先显示，服务端负责保存和转发。
    final outgoingMessage = ChatMessage(
      from: username.value,
      to: isPublicGroup ? groupPeerId : friendId,
      peerId: friendId,
      message: content,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
    _mergeUniqueMessages([outgoingMessage]);
    unawaited(_localMessages.save(username.value, [outgoingMessage]));
    _rememberLastMessage(outgoingMessage);
    return true;
  }

  bool _canSend() {
    if (!connected.value) {
      status.value = 'WebSocket 尚未连接';
      return false;
    }
    if (selectedFriend.value.isEmpty) {
      status.value = '请先从右侧选择聊天对象（公共群聊或用户）';
      return false;
    }
    return true;
  }

  /// 选择图片/视频/文件 → HTTP 上传 → 把结果作为聊天消息发出
  Future<void> sendMedia(MsgKind kind) async {
    if (uploading.value || recording.value) return;
    if (!_canSend()) return;

    try {
      final file = await FilePicker.pickFile(
        type: kind == MsgKind.image
            ? FileType.image
            : kind == MsgKind.video
            ? FileType.video
            : FileType.any,
      );
      if (file == null) return; // 用户取消

      Uint8List? bytes;
      String? path;
      if (kIsWeb) {
        // 用 dynamic 避免不同版本 PlatformFile 字段差异
        bytes = (file as dynamic).bytes as Uint8List?;
      } else {
        path = file.path;
      }
      await _uploadAndSend(name: file.name, path: path, bytes: bytes);
    } catch (e) {
      status.value = '发送异常：$e';
    }
  }

  /// 上传文件并根据服务端返回的类型发送对应消息
  Future<void> _uploadAndSend({
    required String name,
    String? path,
    Uint8List? bytes,
    bool asVoice = false,
    int seconds = 0,
  }) async {
    uploading.value = true;
    status.value = '正在上传 $name ...';
    try {
      final uri = Uri.parse('$httpBase/upload');
      final request = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer ${token.value}';

      if (bytes != null) {
        if (bytes.length > maxUploadBytes) {
          status.value = '文件不能超过 ${maxUploadBytes ~/ 1024 ~/ 1024}MB';
          return;
        }
        request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: name),
        );
      } else if (path != null) {
        final part = await http.MultipartFile.fromPath(
          'file',
          path,
          filename: name,
        );
        if (part.length > maxUploadBytes) {
          status.value = '文件不能超过 ${maxUploadBytes ~/ 1024 ~/ 1024}MB';
          return;
        }
        request.files.add(part);
      } else {
        status.value = '读取文件失败';
        return;
      }

      final streamed = await request.send();
      final body = await streamed.stream.bytesToString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      if (streamed.statusCode != 200 || data['code'] != 0) {
        status.value = (data['msg'] ?? '上传失败').toString();
        return;
      }

      final url = data['url'].toString();
      final size = (data['size'] ?? 0) as int;
      var kind = data['kind'].toString();
      // 用户当普通文件选了 mp3 等音频，按文件发送；只有录音才是语音
      if (kind == 'audio' && !asVoice) kind = 'file';

      switch (kind) {
        case 'image':
          _sendContent('$imgPrefix$url');
          break;
        case 'video':
          _sendContent('$videoPrefix$url');
          break;
        case 'audio':
          _sendContent('$voicePrefix$url|$seconds');
          break;
        default:
          final safeName = name.replaceAll('|', '_');
          _sendContent('$filePrefix$url|$safeName|$size');
      }
    } catch (e) {
      status.value = '上传异常：$e';
    } finally {
      uploading.value = false;
    }
  }

  // ---------------- 语音录制：按住录音，松开发送，上滑取消 ----------------

  Future<void> startRecording() async {
    if (recording.value || _starting || uploading.value) return;
    if (!_canSend()) return;

    _starting = true;
    _stopRequested = false;
    cancelling.value = false;
    try {
      final rec = _recorder ??= AudioRecorder();
      if (!await rec.hasPermission()) {
        status.value = '没有麦克风权限';
        return;
      }

      var path = '';
      if (!kIsWeb) {
        final dir = await getTemporaryDirectory();
        path = '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      }
      await rec.start(
        const RecordConfig(encoder: AudioEncoder.aacLc),
        path: path,
      );

      recording.value = true;
      recordSeconds.value = 0;
      _recordStart = DateTime.now();
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        recordSeconds.value++;
        if (recordSeconds.value >= 60) stopRecording(); // 最长 60 秒
      });
    } catch (e) {
      status.value = '无法录音：$e';
      return;
    } finally {
      _starting = false;
    }

    // 权限弹窗期间用户已经松手
    if (_stopRequested) {
      _stopRequested = false;
      await stopRecording();
    }
  }

  Future<void> stopRecording() async {
    if (_starting) {
      _stopRequested = true;
      return;
    }
    if (!recording.value) return;

    _recordTimer?.cancel();
    recording.value = false;

    final rec = _recorder;
    final ms = DateTime.now()
        .difference(_recordStart ?? DateTime.now())
        .inMilliseconds;
    final cancel = cancelling.value;
    cancelling.value = false;
    if (rec == null) return;

    try {
      if (cancel) {
        await rec.cancel();
        status.value = '已取消发送语音';
        return;
      }
      if (ms < 1000) {
        await rec.cancel();
        status.value = '说话时间太短';
        return;
      }

      final path = await rec.stop();
      if (path == null || path.isEmpty) {
        status.value = '录音失败';
        return;
      }

      final seconds = (ms / 1000).round().clamp(1, 60);
      final name = 'voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      if (kIsWeb) {
        // Web 返回的是 blob URL，需要取回字节
        final resp = await http.get(Uri.parse(path));
        await _uploadAndSend(
          name: name,
          bytes: resp.bodyBytes,
          asVoice: true,
          seconds: seconds,
        );
      } else {
        await _uploadAndSend(
          name: name,
          path: path,
          asVoice: true,
          seconds: seconds,
        );
      }
    } catch (e) {
      status.value = '语音发送失败：$e';
    }
  }

  Future<void> disconnect() async {
    final activeCallId = _activeCallId;
    if (activeCallId != null) {
      _ws?.sendJson({'type': 'call_hangup', 'call_id': activeCallId});
    }
    await _finishCall();
    final currentToken = token.value;
    if (currentToken.isNotEmpty) {
      try {
        await _authService.logout(currentToken);
      } catch (e) {
        debugPrint('服务端注销失败：$e');
      }
    }

    await _messageSub?.cancel();
    await _openSub?.cancel();
    await _closeSub?.cancel();
    await _errorSub?.cancel();
    await _stateSub?.cancel();

    _ws?.close();
    _ws = null;
    _cachedIceServers = null;
    _cachedIceExpiry = null;
    _callIceServers = null;
    _failPendingIceConfigRequests(StateError('客户端已断开'));

    connected.value = false;
    loggedIn.value = false;
    token.value = '';
    profile.value = {};
    final pendingProfileSave = _profileSaveCompleter;
    _profileSaveCompleter = null;
    if (pendingProfileSave != null && !pendingProfileSave.isCompleted) {
      pendingProfileSave.completeError(StateError('连接已断开'));
    }
    onlineUsers.clear();
    publicGroupMembers.clear();
    publicGroupMembersLoading.value = false;
    friends.clear();
    conversationIds.clear();
    _hasLocalConversationIndex = null;
    pendingRequests.clear();
    privateGroups.clear();
    exitedGroups.clear();
    groupInvites.clear();
    groupMemberRows.clear();
    ++_selectionGeneration;
    selectedFriend.value = '';
    messages.clear();
    conversationLastMessages.value = {};
    _locallyDeletedMessageKeys.clear();
    _localDeletionOwner = null;
    _historyCursor = null;
    historyHasMore.value = false;
    historyLoading.value = false;
    _loadingOlderHistory = false;
    unread.value = {};
    status.value = '已退出';
  }

  Future<void> dispose() async {
    _recordTimer?.cancel();
    await _recorder?.dispose();
    await disconnect();
    await _stopOutgoingRing();
    _authService.close();

    // Release every reactive state owned by this controller after all
    // asynchronous shutdown work has completed.
    username.dispose();
    nickname.dispose();
    profile.dispose();
    token.dispose();
    status.dispose();
    connected.dispose();
    loggedIn.dispose();
    uploading.dispose();
    recording.dispose();
    cancelling.dispose();
    recordSeconds.dispose();
    friends.dispose();
    onlineUsers.dispose();
    publicGroupMembers.dispose();
    publicGroupMembersLoading.dispose();
    pendingRequests.dispose();
    privateGroups.dispose();
    exitedGroups.dispose();
    groupInvites.dispose();
    groupMemberRows.dispose();
    groupMembersGroupId.dispose();
    messages.dispose();
    conversationLastMessages.dispose();
    historyHasMore.dispose();
    historyLoading.dispose();
    selectedFriend.dispose();
    conversationIds.dispose();
    hiddenConversationIds.dispose();
    _stopIncomingAlert();
    callState.dispose();
    callPeerId.dispose();
    callMedia.dispose();
    callStatus.dispose();
    callMicrophoneEnabled.dispose();
    callCameraEnabled.dispose();
    unread.dispose();
  }
}
