import 'package:layerx/layerx.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import '../widgets/desktop_window_shell.dart';
import 'package:http/http.dart' as http;
import 'package:rxflare/rxflare.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_config.dart';
import '../core/app_theme_controller.dart';
import '../models/chat_message.dart';
import '../controllers/chat_controller.dart';
import 'mobile_profile_page.dart';
import '../services/webrtc_call_service.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final chat = ChatController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _messageScrollController = ScrollController();
  final _conversationScrollController = ScrollController();
  final _contactsScrollController = ScrollController();
  final _contactProfileScrollController = ScrollController();
  bool _contactProfileScrollbarHovered = false;
  bool _messageScrollbarHovered = false;
  bool _conversationScrollbarHovered = false;
  bool _contactsScrollbarHovered = false;
  bool _desktopGroupInfoOpen = false;
  bool _desktopGroupMembersExpanded = false;
  String _desktopGroupMemberQuery = '';

  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  final nicknameController = TextEditingController();
  final registerMode = false.rx;
  final messageController = TextEditingController();
  final _mobileSearchController = TextEditingController();
  final _mobileSearchQuery = ''.rx;
  final voiceMode = false.rx; // true：显示“按住 说话”
  final _mobileTab = 0.rx;
  final _desktopTab = 0.rx; // 0：消息，1：通讯录
  final _desktopContactProfileId = RxState<String?>(null);
  final _desktopContactsSection = 'friends'.rx;
  final _mobileConversationOpen = false.rx;
  double _downY = 0;

  /// 宽屏（桌面 / 平板横屏）阈值
  bool get _isWide => MediaQuery.sizeOf(context).width >= 700;

  bool get _isIOS => Theme.of(context).platform == TargetPlatform.iOS;

  @override
  void dispose() {
    chat.dispose();
    registerMode.dispose();
    _mobileSearchQuery.dispose();
    voiceMode.dispose();
    _mobileTab.dispose();
    _desktopTab.dispose();
    _desktopContactProfileId.dispose();
    _desktopContactsSection.dispose();
    _mobileConversationOpen.dispose();
    usernameController.dispose();
    passwordController.dispose();
    nicknameController.dispose();
    messageController.dispose();
    _mobileSearchController.dispose();
    _messageScrollController.dispose();
    _conversationScrollController.dispose();
    _contactsScrollController.dispose();
    _contactProfileScrollController.dispose();
    super.dispose();
  }

  Future<void> _showCameraPreview() async {
    if (chat.callState.value != 'idle') {
      LayerX.toast('请先结束当前通话，再测试摄像头', context: context);
      return;
    }

    final service = WebRtcCallService(
      iceServers: const [],
      onError: (error) => debugPrint('摄像头预览错误：$error'),
    );
    var cameras = <MediaDeviceInfo>[];
    String? selectedDeviceId;
    var status = '正在检测摄像头设备...';
    try {
      cameras = await service.detectCameras();
      final selectable = cameras.where((camera) => camera.deviceId.isNotEmpty);
      selectedDeviceId = selectable.isNotEmpty ? selectable.first.deviceId : null;
      status = cameras.isEmpty
          ? '没有检测到摄像头。请检查 Windows 摄像头权限、设备管理器和摄像头连接。'
          : '检测到 ${cameras.length} 个摄像头，请选择设备后启动预览。';
      if (!mounted) return;

      await LayerX.custom<void>(
      Builder(builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final cameraItems = <DropdownMenuItem<String>>[
              const DropdownMenuItem(value: '', child: Text('系统默认摄像头')),
              for (var i = 0; i < cameras.length; i++)
                if (cameras[i].deviceId.isNotEmpty)
                  DropdownMenuItem(
                    value: cameras[i].deviceId,
                    child: Text(
                      cameras[i].label.trim().isEmpty ? '摄像头 ${i + 1}' : cameras[i].label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
            ];
            final selected = selectedDeviceId ?? '';
            return Material(
  color: Theme.of(context).dialogBackgroundColor,
  borderRadius: BorderRadius.circular(16),
  clipBehavior: Clip.antiAlias,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(children: [
                      Icon(Icons.videocam_rounded, color: Color(0xFF07C160)),
                      SizedBox(width: 8),
                      Text('摄像头设备检测'),
                    ]),
          const SizedBox(height: 16),
          SizedBox(
                      width: 520,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            const Expanded(child: Text('选择摄像头设备')),
                            IconButton(
                              tooltip: '重新检测设备',
                              onPressed: () async {
                                setDialogState(() => status = '正在重新检测...');
                                try {
                                  final found = await service.detectCameras();
                                  setDialogState(() {
                                    cameras = found;
                                    final ids = found.map((camera) => camera.deviceId).where((id) => id.isNotEmpty);
                                    selectedDeviceId = ids.isNotEmpty ? ids.first : null;
                                    status = found.isEmpty
                                        ? '没有检测到摄像头。检查设备管理器和 Windows 隐私权限。'
                                        : '重新检测完成：${found.length} 个摄像头。';
                                  });
                                } catch (error) {
                                  setDialogState(() => status = '设备检测失败：$error');
                                }
                              },
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                          ]),
                          DropdownButtonFormField<String>(
                            initialValue: selected,
                            isExpanded: true,
                            items: cameraItems,
                            onChanged: (value) => setDialogState(() {
                              selectedDeviceId = value == null || value.isEmpty ? null : value;
                            }),
                            decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            height: 280,
                            decoration: BoxDecoration(color: const Color(0xFF15191F), borderRadius: BorderRadius.circular(12)),
                            clipBehavior: Clip.antiAlias,
                            child: service.localStream != null
                                ? RTCVideoView(
                                    service.localRenderer,
                                    mirror: true,
                                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                                  )
                                : const Center(
                                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                                      Icon(Icons.videocam_off_outlined, color: Colors.white70, size: 44),
                                      SizedBox(height: 10),
                                      Text('尚未启动摄像头', style: TextStyle(color: Colors.white70)),
                                    ]),
                                  ),
                          ),
                          const SizedBox(height: 10),
                          Text(status, style: const TextStyle(fontSize: 13)),
                        ],
                      ),
                    ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
                      TextButton(
                        onPressed: () async {
                          try {
                            chat.setPreferredCameraDevice(selectedDeviceId);
                            await service.stopPreview();
                            await service.startPreview(deviceId: selectedDeviceId);
                            setDialogState(() => status = '摄像头已启动，正在显示实时画面。');
                          } catch (error) {
                            setDialogState(() => status = '启动失败：$error');
                          }
                        },
                        child: Text(service.localStream == null ? '启动预览' : '切换设备并预览'),
                      ),
                      FilledButton(onPressed: () => LayerX.dismiss<void>(dialogContext), child: const Text('关闭')),
                    ],
          ),
        ],
      ),
    ),
  ),
);
          },
        ),
      ),
      barrierDismissible: false);
    } catch (error) {
      if (mounted) {
        LayerX.toast('摄像头检测失败：$error', context: context);
      }
    } finally {
      await service.close();
    }
  }

  void send() {
    chat.sendMessage(messageController.text);
    messageController.clear();
  }

  Future<void> _confirmDeleteMessage(ChatMessage message) async {
    final confirmed = await LayerX.confirm(
                              '只会从本机聊天记录中删除，不影响对方看到的消息。',
                              context: context,
                              title: '删除这条消息？',
                              yesText: '删除',
                              noText: '取消',
                              barrierDismissible: true,
                            );
    if (confirmed == true) {
      await chat.deleteMessageLocally(message);
    }
  }

  /// 选择聊天对象后，窄屏自动关闭 Drawer
  void _selectAndClose(VoidCallback select) {
    select();
    if (!_isWide) {
      _mobileConversationOpen.value = true;
      _scaffoldKey.currentState?.closeDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Scaffold(
      key: _scaffoldKey,
      backgroundColor: _isWide ? Colors.transparent : Theme.of(context).scaffoldBackgroundColor,
      appBar: _isWide
          ? null
          : PreferredSize(
              preferredSize: const Size.fromHeight(kToolbarHeight),
              child: Rx(() => AppBar(
              backgroundColor: Theme.of(context).appBarTheme.backgroundColor,
              foregroundColor: Theme.of(context).appBarTheme.foregroundColor,
              elevation: 0,
              scrolledUnderElevation: 0,
              title: Text(
                _mobileConversationOpen.value
                    ? _mobileChatTitle()
                    : const ['消息', '通讯录', '发现', '我'][_mobileTab.value],
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
              ),
              leading: _mobileConversationOpen.value
                  ? IconButton(
                      tooltip: '返回会话列表',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => _mobileConversationOpen.value = false,
                    )
                  : null,
              actions: [
                if (!_mobileConversationOpen.value && _mobileTab.value == 0)
                  PopupMenuButton<String>(
                    tooltip: '更多',
                    icon: const Icon(Icons.add_circle_outline_rounded),
                    onSelected: (action) {
                      if (action == 'friend') {
                        _showAddFriendDialog();
                      } else if (action == 'group') {
                        _showCreateGroupDialog();
                      } else if (action == 'refresh') {
                        chat.requestOnlineList();
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'friend', child: Row(children: [
                      Icon(Icons.person_add_alt_1), SizedBox(width: 12), Text('添加朋友'),
                    ])),
                    PopupMenuItem(value: 'group', child: Row(children: [
                      Icon(Icons.groups_outlined), SizedBox(width: 12), Text('创建群聊'),
                    ])),
                    PopupMenuItem(value: 'refresh', child: Row(children: [
                      Icon(Icons.refresh), SizedBox(width: 12), Text('刷新消息'),
                    ])),
                    ],
                  ),
                if (_mobileConversationOpen.value)
                  Obx(() {
                    final id = chat.selectedFriend.value;
                    if (id == groupPeerId) {
                      return IconButton(
                        tooltip: '群成员',
                        onPressed: _showPublicGroupMembers,
                        icon: const Icon(Icons.people_outline_rounded),
                      );
                    }
                    final online = chat.friends.value.any((f) =>
                        f['user_id'] == id && f['online'] == true);
                    if (!online) return const SizedBox.shrink();
                    return Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: '语音通话',
                        onPressed: () => chat.startCall(id),
                        icon: const Icon(Icons.call_rounded),
                      ),
                      IconButton(
                        tooltip: '视频通话',
                        onPressed: () => chat.startCall(id, video: true),
                        icon: const Icon(Icons.videocam_rounded),
                      ),
                    ]);
                  }),

              ],
            )),
            ),
      bottomNavigationBar: Rx(() {
        if (_isWide || !chat.loggedIn.value || _mobileConversationOpen.value ||
            chat.callState.value != 'idle') {
          return const SizedBox.shrink();
        }
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(top: BorderSide(color: Theme.of(context).dividerColor, width: 0.6)),
          ),
          child: BottomNavigationBar(
            currentIndex: _mobileTab.value,
            onTap: (index) {
              _mobileTab.value = index;
              _mobileConversationOpen.value = false;
              _mobileSearchController.clear();
              _mobileSearchQuery.value = '';
            },
            type: BottomNavigationBarType.fixed,
            backgroundColor: Theme.of(context).colorScheme.surface,
            elevation: 0,
            selectedItemColor: Theme.of(context).colorScheme.primary,
            unselectedItemColor: Theme.of(context).colorScheme.onSurfaceVariant,
            selectedFontSize: 11,
            unselectedFontSize: 11,
            iconSize: 22,
            items: [
              const BottomNavigationBarItem(icon: Icon(Icons.chat_bubble_outline), activeIcon: Icon(Icons.chat_bubble), label: '消息'),
              BottomNavigationBarItem(
                icon: Obx(() => _friendRequestNavIcon(Icons.people_alt_outlined, chat.pendingRequests.length)),
                activeIcon: Obx(() => _friendRequestNavIcon(Icons.people_alt, chat.pendingRequests.length)),
                label: '通讯录',
              ),
              const BottomNavigationBarItem(icon: Icon(Icons.explore_outlined), activeIcon: Icon(Icons.explore), label: '发现'),
              const BottomNavigationBarItem(icon: Icon(Icons.person_outline), activeIcon: Icon(Icons.person), label: '我'),
            ],
          ),
        );
      }),
      body: Rx(() {
        if (!chat.loggedIn.value) return loginView();
        if (_isWide) return chatView();
        if (_mobileConversationOpen.value) return chatView();
        switch (_mobileTab.value) {
          case 0:
            return _mobileMessagesPage();
          case 1:
            return _mobileContactsPage();
          case 2: {
            return _mobileDiscoverPage();
          }
          default:
            return _mobileMePage();
        }
      }),
      ),
      _globalCallOverlay(),
    ]);
  }

  Widget _globalCallOverlay() => Obx(() {
        final state = chat.callState.value;
        if (state == 'idle') return const SizedBox.shrink();

        final service = chat.activeCallService;
        final isIncoming = state == 'incoming';
        final isVideo = chat.callMedia.value == 'video';
        final isWideCall = MediaQuery.sizeOf(context).width >= 700;
        final peer = chat.callPeerId.value;

        return Positioned.fill(
          child: Material(
            color: const Color(0xFF101419),
            child: SafeArea(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (isVideo && service != null)
                    Positioned.fill(
                      child: ValueListenableBuilder(
                        valueListenable: service.remoteRenderer,
                        builder: (context, rendererValue, _) {
                          // flutter_webrtc's native RTCVideoView chooses its
                          // Texture child during build. Rebuild that child when
                          // srcObject changes renderVideo from false to true.
                          return RTCVideoView(
                            service.remoteRenderer,
                            key: ValueKey(
                              'remote-${identityHashCode(service)}-${rendererValue.renderVideo}',
                            ),
                            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                          );
                        },
                      ),
                    )
                  else
                    Positioned.fill(
                      child: Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF26313B), Color(0xFF101419)],
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CircleAvatar(
                              radius: isWideCall ? 62 : 52,
                              backgroundColor: const Color(0xFF34433F),
                              child: Text(
                                peer.isEmpty ? '?' : peer.substring(0, 1).toUpperCase(),
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: isWideCall ? 44 : 36,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              peer,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              isIncoming ? '邀请你进行通话' : chat.callStatus.value,
                              style: const TextStyle(color: Colors.white70, fontSize: 14),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: 116,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.black.withValues(alpha: 0.62), Colors.transparent],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: isWideCall ? 28 : 18,
                    right: isWideCall ? 28 : 18,
                    top: 12,
                    child: Row(
                      children: [
                        const Icon(Icons.circle, color: Color(0xFF20D477), size: 9),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                peer,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                isIncoming ? '来电' : chat.callStatus.value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white70, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isVideo && service != null && !isIncoming)
                    Positioned(
                      top: isWideCall ? 82 : 76,
                      right: isWideCall ? 28 : 16,
                      width: isWideCall ? 220 : 116,
                      height: isWideCall ? 164 : 154,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: const Color(0xFF252B32),
                            border: Border.all(color: Colors.white24, width: 1),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ValueListenableBuilder(
                                valueListenable: service.localRenderer,
                                builder: (context, rendererValue, _) {
                                  return RTCVideoView(
                                    service.localRenderer,
                                    key: ValueKey(
                                      'local-${identityHashCode(service)}-${rendererValue.renderVideo}',
                                    ),
                                    mirror: true,
                                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                                  );
                                },
                              ),
                              Positioned(
                                left: 8,
                                bottom: 7,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Colors.black54,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text('我', style: TextStyle(color: Colors.white, fontSize: 11)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: EdgeInsets.fromLTRB(isWideCall ? 24 : 12, 38, isWideCall ? 24 : 12, isWideCall ? 26 : 18),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.82)],
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isIncoming) ...[
                            Text(
                              '$peer 邀请你进行${isVideo ? '视频' : '语音'}通话',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 20),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _callActionButton(
                                  icon: Icons.call_end_rounded,
                                  label: '拒绝',
                                  color: const Color(0xFFE5484D),
                                  onPressed: chat.rejectIncomingCall,
                                  wide: isWideCall,
                                ),
                                const SizedBox(width: 28),
                                _callActionButton(
                                  icon: Icons.call_rounded,
                                  label: '接听',
                                  color: const Color(0xFF16A765),
                                  onPressed: chat.acceptIncomingCall,
                                  wide: isWideCall,
                                ),
                              ],
                            ),
                          ] else ...[
                            Text(
                              chat.callStatus.value,
                              style: const TextStyle(color: Colors.white70, fontSize: 13),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 18),
                            Wrap(
                              alignment: WrapAlignment.center,
                              spacing: isWideCall ? 28 : 18,
                              runSpacing: 14,
                              children: [
                                if (isVideo)
                                  _callActionButton(
                                    icon: chat.callCameraEnabled.value ? Icons.videocam_rounded : Icons.videocam_off_rounded,
                                    label: chat.callCameraEnabled.value ? '摄像头' : '打开摄像头',
                                    color: chat.callCameraEnabled.value ? const Color(0xFF343B43) : const Color(0xFF59616B),
                                    onPressed: chat.toggleCallCamera,
                                    wide: isWideCall,
                                  ),
                                _callActionButton(
                                  icon: chat.callMicrophoneEnabled.value ? Icons.mic_rounded : Icons.mic_off_rounded,
                                  label: chat.callMicrophoneEnabled.value ? '麦克风' : '已静音',
                                  color: chat.callMicrophoneEnabled.value ? const Color(0xFF343B43) : const Color(0xFF59616B),
                                  onPressed: chat.toggleCallMicrophone,
                                  wide: isWideCall,
                                ),
                                if (isVideo)
                                  _callActionButton(
                                    icon: Icons.cameraswitch_rounded,
                                    label: '切换摄像头',
                                    color: const Color(0xFF343B43),
                                    onPressed: chat.switchCallCamera,
                                    wide: isWideCall,
                                  ),
                                _callActionButton(
                                  icon: Icons.call_end_rounded,
                                  label: '挂断',
                                  color: const Color(0xFFE5484D),
                                  onPressed: chat.hangupCall,
                                  wide: isWideCall,
                                  prominent: true,
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
    });


  String _mobileChatTitle() {
    final id = chat.selectedFriend.value;
    if (id == groupPeerId) return '公共群聊';
    for (final group in chat.privateGroups.value) {
      if (group['group_id'] == id) return (group['name'] ?? id).toString();
    }
    for (final group in chat.exitedGroups.value) {
      if (group['group_id'] == id) return (group['name'] ?? id).toString();
    }
    for (final friend in chat.friends.value) {
      if (friend['user_id'] == id) return (friend['nickname'] ?? id).toString();
    }
    return id.isEmpty ? '聊天' : id;
  }

  Widget _mobileMessagesPage() => Container(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Column(
      children: [
        _mobileSearchBar('搜索'),
        Expanded(
          child: Obx(() {
            final lastMessages = chat.conversationLastMessages.value;
            final unread = chat.unread.value;
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final entries = <Map<String, dynamic>>[
              {
                'id': groupPeerId,
                'title': '公共群聊',
                'group': true,
                'subtitle': 'GroupIM 公共群',
              },
              ...chat.privateGroups.map((group) => {
                    'id': group['group_id'].toString(),
                    'title': (group['name'] ?? group['group_id']).toString(),
                    'group': true,
                    'subtitle': '群聊 · ${group['owner_id'] == chat.username.value ? '群主' : '群成员'}',
                  }),
              ...chat.exitedGroups.map((group) => {
                    'id': group['group_id'].toString(),
                    'title': (group['name'] ?? group['group_id']).toString(),
                    'group': true,
                    'subtitle': '已退出群聊 · 历史记录',
                  }),
              ...chat.conversationFriends.map((friend) => {
                    'id': friend['user_id'].toString(),
                    'title': (friend['nickname'] ?? friend['user_id']).toString(),
                    'group': false,
                    'subtitle': friend['online'] == true ? '在线' : '离线',
                  }),
            ];
            entries.sort((a, b) {
              final aTime = lastMessages[a['id']]?.timestamp ?? 0;
              final bTime = lastMessages[b['id']]?.timestamp ?? 0;
              return bTime.compareTo(aTime);
            });
            final filtered = entries.where((entry) {
              if (query.isEmpty) return true;
              final id = entry['id'].toString().toLowerCase();
              final title = entry['title'].toString().toLowerCase();
              final preview = _mobileMessagePreview(lastMessages[entry['id']]).toLowerCase();
              return id.contains(query) || title.contains(query) || preview.contains(query);
            }).toList();

            if (filtered.isEmpty) {
              return const Center(
                child: Text('没有找到相关会话', style: TextStyle(color: Color(0xFF999999))),
              );
            }
            return ListView.separated(
              itemCount: filtered.length,
              separatorBuilder: (_, _) => Divider(
                height: 1, thickness: 0.5, indent: 84, color: Theme.of(context).dividerColor,
              ),
              itemBuilder: (context, index) {
                final entry = filtered[index];
                final id = entry['id'].toString();
                final title = entry['title'].toString();
                final message = lastMessages[id];
                final count = unread[id] ?? 0;
                return InkWell(
                  onTap: () => _selectAndClose(() {
                    if (id == groupPeerId) {
                      chat.selectGroup();
                    } else {
                      chat.selectFriend(id);
                    }
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                    child: Row(
                      children: [
                        _mobileAvatar(title, group: entry['group'] == true, radius: 26),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 16, color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w500)),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(_mobileConversationTime(message?.timestamp),
                                    style: const TextStyle(fontSize: 11, color: Color(0xFF999999))),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(_mobileMessagePreview(message),
                                      maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13, color: Color(0xFF999999))),
                                  ),
                                  if (count > 0) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                                      padding: const EdgeInsets.symmetric(horizontal: 5),
                                      alignment: Alignment.center,
                                      decoration: const BoxDecoration(color: Color(0xFFFA5151), shape: BoxShape.circle),
                                      child: Text(count > 99 ? '99+' : '$count',
                                        style: const TextStyle(color: Colors.white, fontSize: 10, height: 1.2)),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          }),
        ),
      ],
    ),
  );

  Widget _mobileContactsPage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Column(
      children: [
        _mobileSearchBar('搜索联系人'),
        Expanded(
          child: Obx(() {
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final friends = chat.friends.where((friend) {
              final name = (friend['nickname'] ?? friend['user_id']).toString().toLowerCase();
              final id = friend['user_id'].toString().toLowerCase();
              return query.isEmpty || name.contains(query) || id.contains(query);
            }).toList();
            return ListView(
              children: [
                ListTile(
                  leading: _mobileAvatar('新的朋友', color: const Color(0xFFFA9D3B)),
                  title: const Text('新的朋友'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (chat.pendingRequests.isNotEmpty)
                      _mobileUnreadBadge(chat.pendingRequests.length),
                    const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
                  ]),
                  onTap: () => _showFriendRequestsSheet(),
                ),
                const Divider(height: 1, indent: 72),
                ListTile(
                  leading: _mobileAvatar('群聊', group: true),
                  title: const Text('群聊'),
                  subtitle: Text('${chat.privateGroups.length} 个群聊'),
                  trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
                  onTap: _showMobileGroupsSheet,
                ),
                const Divider(height: 1, indent: 72),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 18, 16, 8),
                  child: Text('我的好友', style: TextStyle(fontSize: 13, color: Color(0xFF888888))),
                ),
                if (friends.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('暂无匹配的好友', textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF999999))),
                  ),
                ...friends.map((friend) {
                  final id = friend['user_id'].toString();
                  final name = (friend['nickname'] ?? id).toString();
                  return Column(
                    children: [
                      ListTile(
                        leading: _mobileAvatar(name, avatarUrl: friend['avatar_url']?.toString()),
                        title: Text(name),
                        subtitle: Text(id, style: const TextStyle(fontSize: 12, color: Color(0xFF999999))),
                        trailing: Icon(Icons.circle, size: 8,
                          color: friend['online'] == true ? const Color(0xFF07C160) : const Color(0xFFCCCCCC)),
                        onTap: () => _showMobileContactProfile(id),
                      ),
                      const Divider(height: 1, indent: 72),
                    ],
                  );
                }),
              ],
            );
          }),
        ),
      ],
    ),
  );

  /// On mobile, contacts open a profile first; only its actions start a chat/call.
  void _showMobileContactProfile(String id) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (profileContext) => Scaffold(
          backgroundColor: Theme.of(profileContext).scaffoldBackgroundColor,
          appBar: AppBar(
            title: const Text('好友信息'),
          ),
          body: Obx(() {
            final matches = chat.friends.where(
              (friend) => friend['user_id'].toString() == id,
            );
            if (matches.isEmpty) {
              return const Center(child: Text('该好友资料暂不可用'));
            }
            final friend = matches.first;
            final name = (friend['nickname'] ?? id).toString();
            final online = friend['online'] == true;
            return SafeArea(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                children: [
                  Row(
                    children: [
                      _mobileAvatar(name, radius: 36, avatarUrl: friend['avatar_url']?.toString()),
                      const SizedBox(width: 18),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name, style: const TextStyle(
                              fontSize: 23, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 8),
                            Text('GroupIM ID：$id', style: const TextStyle(
                              fontSize: 14, color: Color(0xFF777777))),
                            const SizedBox(height: 6),
                            Text(online ? '在线' : '离线', style: TextStyle(
                              color: online ? const Color(0xFF07C160) : const Color(0xFF999999))),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),
                  const Divider(),
                  _desktopProfileInfoRow('昵称', name),
                  _desktopProfileInfoRow('GroupIM ID', id),
                  _desktopProfileInfoRow('状态', online ? '在线' : '离线'),
                  if ((friend['gender'] ?? '').toString().isNotEmpty) _desktopProfileInfoRow('性别', friend['gender'].toString()),
                  if ((friend['region'] ?? '').toString().isNotEmpty) _desktopProfileInfoRow('地区', friend['region'].toString()),
                  if ((friend['signature'] ?? '').toString().isNotEmpty) _desktopProfileInfoRow('个性签名', friend['signature'].toString()),
                  const SizedBox(height: 32),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF07C160),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    onPressed: () {
                      Navigator.of(profileContext, rootNavigator: true).pop();
                      _mobileTab.value = 0;
                      _selectAndClose(() => chat.selectFriend(id));
                    },
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: const Text('发信息'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: online ? () {
                      Navigator.of(profileContext, rootNavigator: true).pop();
                      chat.startCall(id);
                    } : null,
                    icon: const Icon(Icons.call_outlined),
                    label: const Text('语音通话'),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: online ? () {
                      Navigator.of(profileContext, rootNavigator: true).pop();
                      chat.startCall(id, video: true);
                    } : null,
                    icon: const Icon(Icons.videocam_outlined),
                    label: const Text('视频通话'),
                  ),
                ],
              ),
            );
          }),
        ),
      ),
    );
  }

  void _showFriendRequestsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.65,
          child: Obx(() {
            if (chat.pendingRequests.isEmpty) {
              return const Center(child: Text('暂无新的好友申请'));
            }
            return ListView(
              children: [
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: Text('新的朋友', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
                ...chat.pendingRequests.map((request) {
                  final id = request['user_id'].toString();
                  final name = (request['nickname'] ?? id).toString();
                  return ListTile(
                    leading: _mobileAvatar(name),
                    title: Text(name),
                    subtitle: Text(id),
                    trailing: Wrap(spacing: 4, children: [
                      IconButton(
                        tooltip: '接受',
                        onPressed: () => chat.acceptFriendRequest(id),
                        icon: const Icon(Icons.check_circle, color: Color(0xFF07C160)),
                      ),
                      IconButton(
                        tooltip: '拒绝',
                        onPressed: () => chat.rejectFriendRequest(id),
                        icon: const Icon(Icons.close, color: Color(0xFF999999)),
                      ),
                    ]),
                  );
                }),
              ],
            );
          }),
        ),
      ),
    );
  }

  Widget _mobileDiscoverPage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: ListView(
      children: [
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('公共群聊', group: true),
          title: const Text('公共群聊'),
          subtitle: const Text('进入所有在线成员可见的群聊'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: () => _selectAndClose(chat.selectGroup),
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('我的群聊', group: true),
          title: const Text('我的群聊'),
          subtitle: Text('${chat.privateGroups.length} 个群组'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: _showMobileGroupsSheet,
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: _mobileAvatar('添加朋友', color: const Color(0xFFFA9D3B)),
          title: const Text('添加朋友'),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
          onTap: _showAddFriendDialog,
        ),

      ],
    ),
  );

  void _showMobileGroupsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.7,
          child: Obx(() => ListView(
            children: [
              const Padding(
                padding: EdgeInsets.all(18),
                child: Text('我的群聊', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              ),
              ListTile(
                leading: _mobileAvatar('公共群聊', group: true),
                title: const Text('公共群聊'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _selectAndClose(chat.selectGroup);
                },
              ),
              ...chat.privateGroups.map((group) {
                final id = group['group_id'].toString();
                final name = (group['name'] ?? id).toString();
                return ListTile(
                  leading: _mobileAvatar(name, group: true),
                  title: Text(name),
                  subtitle: Text(id),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _selectAndClose(() => chat.selectFriend(id));
                  },
                );
              }),
            ],
          )),
        ),
      ),
    );
  }

  Widget _mobileMePage() => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: ListView(
      children: [
        Material(
          color: Theme.of(context).colorScheme.surface,
          child: InkWell(
            onTap: () {
              chat.requestProfile();
              Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
                builder: (_) => MobileProfilePage(chat: chat),
              ));
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 26),
              child: Obx(() {
                final nickname = chat.nickname.value.trim().isEmpty
                    ? chat.username.value
                    : chat.nickname.value;
                return Row(
                  children: [
                    _mobileAvatar(nickname, radius: 32, avatarUrl: chat.profile.value['avatar_url']?.toString()),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            nickname,
                            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            '账号：${chat.username.value}',
                            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.qr_code_2, color: Theme.of(context).colorScheme.onSurfaceVariant, size: 24),
                    const SizedBox(width: 8),
                    Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ],
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: const Icon(Icons.settings_rounded, color: Color(0xFF07C160)),
          title: const Text('设置'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _showSettingsDialog,
        ),
        const SizedBox(height: 10),
        ListTile(
          tileColor: Theme.of(context).colorScheme.surface,
          leading: const Icon(Icons.logout_rounded, color: Colors.red),
          title: const Text('退出登录', style: TextStyle(color: Colors.red)),
          onTap: chat.disconnect,
        ),
      ],
    ),
  );

  Widget _mobileSearchBar(String hint) => Rx(() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
    child: SizedBox(
      height: 36,
      child: TextField(
        controller: _mobileSearchController,
        onChanged: (value) => _mobileSearchQuery.value = value,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(color: Color(0xFF999999), fontSize: 14),
          prefixIcon: const Icon(Icons.search, size: 19, color: Color(0xFF999999)),
          suffixIcon: _mobileSearchQuery.value.isEmpty ? null : IconButton(
            icon: const Icon(Icons.close, size: 17),
            onPressed: () {
              _mobileSearchController.clear();
              _mobileSearchQuery.value = '';
            },
          ),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          filled: true,
          fillColor: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF303030)
              : const Color(0xFFF2F2F2),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: BorderSide.none),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(7), borderSide: BorderSide.none),
        ),
      ),
    ),
  ));

  Widget _mobileAvatar(
    String label, {
    bool group = false,
    double radius = 23,
    Color? color,
    String? avatarUrl,
  }) {
    final background = color ?? (group ? const Color(0xFFDCEFE4) : const Color(0xFFE8E8E8));
    final initial = label.isEmpty ? '?' : String.fromCharCode(label.runes.first);
    final imageUrl = avatarUrl?.trim() ?? '';
    return CircleAvatar(
      radius: radius,
      backgroundColor: background,
      backgroundImage: imageUrl.isEmpty
          ? null
          : NetworkImage(Uri.parse(httpBase).resolve(imageUrl).toString()),
      child: group
          ? Icon(Icons.groups_rounded, color: const Color(0xFF16864A), size: radius * 1.05)
          : imageUrl.isNotEmpty
              ? null
              : Text(initial, style: TextStyle(
                  color: const Color(0xFF333333),
                  fontSize: radius * 0.78,
                  fontWeight: FontWeight.w500,
                )),
    );
  }

  String _mobileDisplayName(String userId) {
    for (final friend in chat.friends.value) {
      if (friend['user_id'] == userId) {
        return (friend['nickname'] ?? userId).toString();
      }
    }
    for (final user in chat.onlineUsers.value) {
      if (user['user_id'] == userId) {
        return (user['nickname'] ?? userId).toString();
      }
    }
    return userId;
  }

  Widget _mobileChatAvatar(String name) {
    final label = name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFDCEFE4),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF16864A),
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _friendRequestNavIcon(IconData icon, int count) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(icon),
        if (count > 0)
          Positioned(
            right: -9,
            top: -7,
            child: Container(
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFFFA5151),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: Text(
                count > 99 ? '99+' : '$count',
                style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
              ),
            ),
          ),
      ],
    );
  }

  Widget _mobileUnreadBadge(int count) => Container(
    constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
    padding: const EdgeInsets.symmetric(horizontal: 5),
    decoration: BoxDecoration(
      color: const Color(0xFFFA5151),
      borderRadius: BorderRadius.circular(9),
    ),
    child: Center(
      widthFactor: 1,
      heightFactor: 1,
      child: Text(count > 99 ? '99+' : '$count',
        style: const TextStyle(color: Colors.white, fontSize: 10)),
    ),
  );

  String _mobileMessagePreview(ChatMessage? message) {
    if (message == null) return '点击开始聊天';
    final prefix = message.isMine(chat.username.value) ? '我：' : '';
    switch (message.kind) {
      case MsgKind.image: return '$prefix[图片]';
      case MsgKind.video: return '$prefix[视频]';
      case MsgKind.voice: return '$prefix[语音]';
      case MsgKind.file: return '$prefix[文件]';
      case MsgKind.text: return '$prefix${message.message.replaceAll('\n', ' ')}';
    }
  }

  String _mobileConversationTime(int? timestamp) {
    if (timestamp == null || timestamp <= 0) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final now = DateTime.now();
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      final hour = date.hour.toString().padLeft(2, '0');
      final minute = date.minute.toString().padLeft(2, '0');
      return '$hour:$minute';
    }
    if (date.year == now.year) return '${date.month}/${date.day}';
    return '${date.year}/${date.month}/${date.day}';
  }

  Widget loginView() {
    final maxW = math.min(360.0, MediaQuery.sizeOf(context).width - 32);

    return Center(
      child: SizedBox(
        width: maxW,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.forum, size: _isWide ? 76 : 64, color: Colors.blue),
              const SizedBox(height: 20),
              TextField(
                controller: usernameController,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              if (registerMode.value) ...[
                TextField(
                  controller: nicknameController,
                  decoration: const InputDecoration(
                    labelText: '昵称',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码（至少 6 位）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    final name = usernameController.text.trim();
                    final password = passwordController.text;
                    if (!RegExp(r'^[A-Za-z0-9_]{3,20}$').hasMatch(name)) {
                      chat.status.value = '用户名必须为 3-20 位字母、数字或下划线';
                      return;
                    }
                    if (password.length < 6 || password.length > 64) {
                      chat.status.value = '密码长度必须为 6-64 位';
                      return;
                    }
                    if (registerMode.value) {
                      final nickname = nicknameController.text.trim();
                      chat.register(name, password, nickname.isEmpty ? name : nickname);
                    } else {
                      chat.login(name, password);
                    }
                  },
                  child: Text(registerMode.value ? '注册并登录' : '登录'),
                ),
              ),
              TextButton(
                onPressed: () => registerMode.value = !registerMode.value,
                child: Text(registerMode.value ? '已有账号？返回登录' : '没有账号？立即注册'),
              ),
              const SizedBox(height: 8),
              Obx(() => Text(chat.status.value)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _desktopNavRail() {
    return Obx(() => Container(
        width: 66,
        color: DesktopWindowTheme.backgroundColor.value,
        child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const SizedBox(height: 18),
            Tooltip(
              message: '个人资料',
              child: InkWell(
                borderRadius: BorderRadius.circular(13),
                onTap: _showProfileDialog,
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: const Color(0xFF07C160),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(Icons.forum_rounded,
                      color: Colors.white, size: 25),
                ),
              ),
            ),
            const SizedBox(height: 34),
            _railButton(Icons.chat_bubble_rounded, '消息', _desktopTab.value == 0, () {
              _desktopTab.value = 0;
            }),
            _railButton(Icons.people_alt_rounded, '通讯录', _desktopTab.value == 1, () {
              _desktopTab.value = 1;
            }),
            _railButton(Icons.person_add_alt_1_rounded, '添加好友', false,
                _showAddFriendDialog),
            const Spacer(),
            _railButton(Icons.settings_rounded, '设置', false,
                _showSettingsDialog),
            const SizedBox(height: 8),
            _railButton(Icons.logout_rounded, '退出登录', false, chat.disconnect),
            const SizedBox(height: 18),
          ],
        ),
            ),
      ),
    );
  }

  Widget _railButton(
    IconData icon,
    String tooltip,
    bool selected,
    VoidCallback onPressed,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 13),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          fixedSize: const Size(48, 48),
          backgroundColor:
              selected ? const Color(0xFFD9F2E4) : Colors.transparent,
          foregroundColor:
              selected ? const Color(0xFF07A94E) : const Color(0xFF555555),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(icon, size: 23),
            if (tooltip == '通讯录' && chat.pendingRequests.isNotEmpty)
              Positioned(
                right: -8,
                top: -7,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFA5151),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE7E7E7), width: 1.5),
                  ),
                  child: Text(
                    chat.pendingRequests.length > 99 ? '99+' : '${chat.pendingRequests.length}',
                    style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _desktopChatHeader() {
    return Obx(() {
      final id = chat.selectedFriend.value;
      var isGroup = id == groupPeerId;
      var title = id.isEmpty ? '选择一个会话' : id;
      if (id == groupPeerId) {
        title = chat.publicGroupName.value;
      } else {
        for (var i = 0; i < chat.privateGroups.length; i++) {
          final group = chat.privateGroups[i];
          if (group['group_id'] == id) {
            title = (group['name'] ?? id).toString();
            isGroup = true;
            break;
          }
        }
        if (title == id) {
          for (var i = 0; i < chat.onlineUsers.length; i++) {
            final user = chat.onlineUsers[i];
            if (user['user_id'] == id) {
              title = (user['nickname'] ?? id).toString();
              break;
            }
          }
        }
      }

      var isFriend = false;
      for (var i = 0; i < chat.friends.length; i++) {
        if (chat.friends[i]['user_id'] == id) {
          isFriend = true;
          break;
        }
      }

      return Container(
        height: 64,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        decoration: const BoxDecoration(
          color: Color(0xFFF7F7F7),
          border: Border(
            bottom: BorderSide(color: Color(0xFFE6E6E6)),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF191919),
                      )),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.circle, size: 7,
                          color: chat.connected.value
                              ? const Color(0xFF07C160)
                              : Colors.orange),
                      const SizedBox(width: 6),
                      Text(
                        chat.connected.value
                            ? (isGroup ? '群聊 · 已连接' : '已连接')
                            : '正在连接…',
                        style: const TextStyle(
                          color: Color(0xFF8993A3),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (id == groupPeerId)
              IconButton(
                tooltip: '群聊资料',
                onPressed: () {
                  setState(() {
                    _desktopGroupInfoOpen = !_desktopGroupInfoOpen;
                    if (_desktopGroupInfoOpen) chat.requestPublicGroupMembers();
                  });
                },
                icon: const Icon(Icons.more_horiz_rounded,
                    color: Color(0xFF7D8795)),
              ),
            if (!isGroup && isFriend) ...[
              IconButton(
                tooltip: '语音通话',
                onPressed: () => chat.startCall(id),
                icon: const Icon(Icons.call_rounded,
                    color: Color(0xFF07C160)),
              ),
              IconButton(
                tooltip: '视频通话',
                onPressed: () => chat.startCall(id, video: true),
                icon: const Icon(Icons.videocam_rounded,
                    color: Color(0xFF07C160)),
              ),
            ],
            IconButton(
              tooltip: '刷新在线列表',
              onPressed: chat.requestOnlineList,
              icon: const Icon(Icons.refresh_rounded,
                  color: Color(0xFF7D8795)),
            ),
            IconButton(
              tooltip: '创建私有群组',
              onPressed: _showCreateGroupDialog,
              icon: const Icon(Icons.group_add_outlined,
                  color: Color(0xFF7D8795)),
            ),
          ],
        ),
      );
    });
  }

Widget chatView() {
  final mode = AppThemeController.mode;
  final dark = mode == ThemeMode.dark ||
      (mode == ThemeMode.system && Theme.of(context).brightness == Brightness.dark);
  final isWide = _isWide;

  return Stack(
    children: [
      if (isWide)
        Row(
          children: [
            _desktopNavRail(),
            Obx(() => Container(
                width: 300,
                color: DesktopWindowTheme.backgroundColor.value,
                child: ClipRRect(
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(14),
                    bottomLeft: Radius.circular(14),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Color(0xFFF7F7F7),
                      border: Border(
                        right: BorderSide(color: Color(0xFFE5E5E5)),
                      ),
                    ),
                    child: _desktopTab.value == 0
                        ? friendPanel()
                        : Material(
                            color: Colors.transparent,
                            child: _desktopContactsPanel(),
                          ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Container(
                color: const Color(0xFFF5F5F5),
                child: _desktopTab.value == 0
                    ? Column(
                        children: [
                          _desktopChatHeader(),
                          Expanded(child: messageList()),
                          messageInput(),
                        ],
                      )
                    : _desktopContactProfile(),
              ),
            ),
            Obx(() => _desktopGroupInfoOpen && _desktopTab.value == 0 &&
                    chat.selectedFriend.value == groupPeerId
                ? _desktopPublicGroupInfoPanel()
                : const SizedBox.shrink()),
          ],
        )
      else
        Column(
          children: [
            Expanded(
              child: Container(
                color: dark
                    ? const Color(0xFF000000)
                    : const Color(0xFFEDEDED),
                child: messageList(),
              ),
            ),
            messageInput(),
          ],
        ),

      // ========== 微信风格录音浮层 ==========
      Obx(() {
        if (!chat.recording.value) return const SizedBox.shrink();

        final cancel = chat.cancelling.value;
        final sec = chat.recordSeconds.value;

        return Positioned.fill(
          child: IgnorePointer( // 不拦截下面的手势
            child: Container(
              color: Colors.black.withValues(alpha: 0.45),
              alignment: Alignment.center,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 160,
                height: 160,
                decoration: BoxDecoration(
                  color: cancel
                      ? const Color(0xFFE64340)
                      : const Color(0xFF4C4C4C),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      cancel ? Icons.undo_rounded : Icons.mic,
                      size: 48,
                      color: Colors.white,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      cancel ? '松开取消' : '$sec″',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (!cancel) ...[
                      const SizedBox(height: 6),
                      const Text(
                        '上滑取消',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    ],
  );
}
  Widget chatView111() {
    final isWide = _isWide;

    return Column(
      children: [
        // 顶部状态条
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: 14,
            vertical: isWide ? 9 : 7,
          ),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Row(
            children: [
              Icon(
                Icons.circle,
                size: 10,
                color: chat.connected.value ? Colors.green : Colors.orange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${chat.nickname.value}  ·  ${chat.status.value}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: isWide ? 14 : 13),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: isWide
              ? Row(
                  children: [
                    // 中间：聊天区域
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(child: messageList()),
                          messageInput(),
                        ],
                      ),
                    ),
                    // 右侧：在线用户
                    Container(
                      width: 240,
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerLow,
                        border: Border(
                          left: BorderSide(
                            color: Theme.of(context).dividerColor,
                          ),
                        ),
                      ),
                      child: friendPanel(),
                    ),
                  ],
                )
              // 窄屏：只有聊天区，列表走 Drawer
              : Column(
                  children: [
                    Expanded(child: messageList()),
                    messageInput(),
                  ],
                ),
        ),
      ],
    );
  }

  Widget messageList() {
    return Obx(() {
      final mode = AppThemeController.mode;
      final dark = mode == ThemeMode.dark ||
          (mode == ThemeMode.system && Theme.of(context).brightness == Brightness.dark);
      final friendId = chat.selectedFriend.value;
      final visibleMessages = chat.messages
          .where((item) => item.peerId == friendId)
          .toList();

      if (friendId.isEmpty) {
        return const Center(child: Text('请从右侧选择公共群聊或用户'));
      }

      if (visibleMessages.isEmpty) {
        final hint = friendId == groupPeerId
            ? '公共群聊还没有消息，发送一条让所有在线用户看到吧'
            : '还没有聊天记录，发送一条消息吧';
        return Center(child: Text(hint));
      }

      final maxBubbleW = _isWide
          ? 360.0
          : MediaQuery.sizeOf(context).width * 0.78;

      // reverse: true → 列表从底部开始，新消息/图片加载完成后始终停在最底部；
      // key 随会话变化，切换聊天对象时滚动位置自动重置到底部
      return MouseRegion(
        onEnter: (_) {
          if (_isWide && mounted) setState(() => _messageScrollbarHovered = true);
        },
        onExit: (_) {
          if (_isWide && mounted) setState(() => _messageScrollbarHovered = false);
        },
        child: Scrollbar(
          controller: _messageScrollController,
          thumbVisibility: _isWide && _messageScrollbarHovered,
          child: ListView.builder(
        controller: _messageScrollController,
        key: ValueKey(friendId),
        reverse: true,
        padding: EdgeInsets.all(_isWide ? 16 : 12),
        itemCount: visibleMessages.length + (chat.historyHasMore.value ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == visibleMessages.length) {
            return Obx(() {
              if (!chat.historyHasMore.value) return const SizedBox.shrink();
              return Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: chat.historyLoading.value
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : TextButton.icon(
                          onPressed: chat.loadOlderHistory,
                          icon: const Icon(Icons.history, size: 18),
                          label: const Text('加载更早消息'),
                        ),
                ),
              );
            });
          }
          final item = visibleMessages[visibleMessages.length - 1 - index];
          final mine = item.isMine(chat.username.value);

          final isGroupChat = friendId == groupPeerId || friendId.startsWith('grp_');
          final bubble = Container(
            constraints: BoxConstraints(maxWidth: maxBubbleW),
            padding: EdgeInsets.all(_isWide ? 11 : 10),
            decoration: BoxDecoration(
              color: mine
                  ? const Color(0xFF07C160)
                  : (dark
                      ? const Color(0xFF2C2C2E)
                      : Colors.white),
              borderRadius: BorderRadius.circular(_isWide ? 4 : 6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_isWide) ...[
                  Text(
                    mine ? '我' : item.from,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 4),
                ] else if (isGroupChat && !mine) ...[
                  Text(
                    _mobileDisplayName(item.from),
                    style: const TextStyle(fontSize: 11, color: Color(0xFF888888)),
                  ),
                  const SizedBox(height: 4),
                ],
                DefaultTextStyle.merge(
                  style: TextStyle(
                    color: mine
                        ? const Color(0xFF102015)
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                  child: IconTheme.merge(
                    data: IconThemeData(
                      color: mine
                          ? const Color(0xFF102015)
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                    child: MessageContent(item: item, token: chat.token.value),
                  ),
                ),
              ],
            ),
          );

          final actionableBubble = GestureDetector(
            onLongPress: () => _confirmDeleteMessage(item),
            onSecondaryTap: () => _confirmDeleteMessage(item),
            child: bubble,
          );

          if (_isWide) {
            return Align(
              alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: actionableBubble,
              ),
            );
          }

          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                if (!mine) ...[
                  _mobileChatAvatar(_mobileDisplayName(item.from)),
                  const SizedBox(width: 8),
                ],
                Flexible(child: actionableBubble),
                if (mine) ...[
                  const SizedBox(width: 8),
                  _mobileChatAvatar(chat.nickname.value),
                ],
              ],
            ),
          );
        },
          ),
        ),
      );
    });
  }

  /// Enter 发送，Shift+Enter 换行（输入法组词时的回车不发送）
  KeyEventResult _onInputKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !messageController.value.composing.isValid) {
      send();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _callActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
    required bool wide,
    bool prominent = false,
  }) {
    final diameter = prominent ? (wide ? 62.0 : 58.0) : (wide ? 54.0 : 50.0);
    return SizedBox(
      width: wide ? 92 : 76,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: color,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onPressed,
              child: SizedBox(
                width: diameter,
                height: diameter,
                child: Icon(icon, color: Colors.white, size: prominent ? 29 : 24),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _toolButton(IconData icon, String tip, VoidCallback onTap) {
    return IconButton(
      tooltip: tip,
      onPressed: onTap,
      icon: Icon(icon, size: _isWide ? 24 : 22),
      visualDensity: _isWide ? VisualDensity.standard : VisualDensity.compact,
    );
  }

  Widget messageInput() {
    final theme = Theme.of(context);
    final isWide = _isWide;

    return Rx(() => SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: isWide ? Colors.white : theme.colorScheme.surface,
          border: Border(top: BorderSide(color: isWide ? const Color(0xFFE5E5E5) : theme.dividerColor)), 
        ),
        padding: EdgeInsets.fromLTRB(isWide ? 18 : 8, isWide ? 10 : 8, isWide ? 18 : 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上：输入框 / 按住说话
            if (voiceMode.value)
              voiceHoldButton()
            else
              Focus(
                onKeyEvent: _onInputKey,
                child: TextField(
                  controller: messageController,
                  minLines: isWide ? 3 : 1,
                  maxLines: isWide ? 5 : 4,
                  decoration: InputDecoration(
                    hintText: isWide ? 'Enter 发送，Shift+Enter 换行' : '输入消息...',
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      vertical: isWide ? 8 : 6,
                    ),
                  ),
                ),
              ),
            // 下：工具栏
            Row(
              children: [
                _toolButton(
                  Icons.image_outlined,
                  '发送图片',
                  () => chat.sendMedia(MsgKind.image),
                ),
                _toolButton(
                  Icons.videocam_outlined,
                  '发送视频',
                  () => chat.sendMedia(MsgKind.video),
                ),
                _toolButton(
                  Icons.folder_open_outlined,
                  '发送文件',
                  () => chat.sendMedia(MsgKind.file),
                ),
                const Spacer(),
                Obx(
                  () => chat.uploading.value
                      ? const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.5),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                _toolButton(
                  voiceMode.value ? Icons.keyboard_alt_outlined : Icons.mic_none,
                  voiceMode.value ? '切换为文字输入' : '发送语音',
                  () => voiceMode.value = !voiceMode.value,
                ),
                if (!voiceMode.value) ...[
                  const SizedBox(width: 6),
                  FilledButton(
                    onPressed: send,
                    style: FilledButton.styleFrom(
                      visualDensity: isWide
                          ? VisualDensity.standard
                          : VisualDensity.compact,
                      padding: EdgeInsets.symmetric(
                        horizontal: isWide ? 16 : 12,
                        vertical: isWide ? 12 : 8,
                      ),
                    ),
                    child: const Text('发送'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    ));
  }
/// 按住录音，松开发送，上滑取消（接近微信质感）
Widget voiceHoldButton() {
  final scheme = Theme.of(context).colorScheme;

  return Obx(() {
    final rec = chat.recording.value;
    final cancel = chat.cancelling.value;

    // 颜色与文字（微信风格）
    Color bg;
    Color fg;
    String text;
    if (!rec) {
      bg = scheme.surfaceContainerHighest;
      fg = scheme.onSurface;
      text = '按住 说话';
    } else if (cancel) {
      bg = const Color(0xFFE64340); // 微信红
      fg = Colors.white;
      text = '松开手指，取消发送';
    } else {
      bg = const Color(0xFF07C160); // 微信绿
      fg = Colors.white;
      text = '松开 结束';
    }

    return Listener(
      onPointerDown: (e) {
        _downY = e.position.dy;
        // 触感反馈
        HapticFeedback.mediumImpact();
        chat.startRecording();
      },
      onPointerMove: (e) {
        if (chat.recording.value) {
          final up = (_downY - e.position.dy) > 70;
          if (up != chat.cancelling.value) {
            // 进入/离开取消区时再给一次轻触感
            HapticFeedback.selectionClick();
            chat.cancelling.value = up;
          }
        }
      },
      onPointerUp: (_) => chat.stopRecording(),
      onPointerCancel: (_) {
        chat.cancelling.value = true;
        chat.stopRecording();
      },
      child: AnimatedScale(
        scale: rec ? 0.97 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: double.infinity,
          height: 54,
          margin: const EdgeInsets.only(bottom: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            boxShadow: rec
                ? [
                    BoxShadow(
                      color: bg.withValues(alpha: 0.35),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: fg,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  });
}
  /// 按住录音，松开发送，上滑取消
  Widget voiceHoldButton111() {
    final scheme = Theme.of(context).colorScheme;

    return Obx(() {
      final rec = chat.recording.value;
      final cancel = chat.cancelling.value;
      final sec = chat.recordSeconds.value;

      final color = !rec
          ? scheme.surfaceContainerHighest
          : cancel
          ? Colors.red.shade300
          : scheme.primaryContainer;
      final text = !rec
          ? '按住 说话'
          : cancel
          ? '松开 取消发送'
          : '录音中 $sec″  ·  松开发送，上滑取消';

      return Listener(
        onPointerDown: (e) {
          _downY = e.position.dy;
          chat.startRecording();
        },
        onPointerMove: (e) {
          if (chat.recording.value) {
            chat.cancelling.value = (_downY - e.position.dy) > 60;
          }
        },
        onPointerUp: (_) => chat.stopRecording(),
        onPointerCancel: (_) {
          chat.cancelling.value = true;
          chat.stopRecording();
        },
        child: Container(
          width: double.infinity,
          height: _isWide ? 76 : 64,
          margin: const EdgeInsets.only(bottom: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(_isIOS ? 14 : 8),
          ),
          child: Text(text, style: TextStyle(fontSize: _isWide ? 16 : 15)),
        ),
      );
    });
  }

  void _showSettingsDialog() {
    LayerX.dialog<void>(
      builder: (dialogContext) => ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: 560,
          maxHeight: 760,
        ),
        child: AlertDialog(
          backgroundColor: Theme.of(context).dialogBackgroundColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: const Row(
            children: [
              Icon(Icons.settings_rounded, color: Color(0xFF07C160)),
              SizedBox(width: 10),
              Text('设置'),
            ],
          ),
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          content: SizedBox(
            width: (MediaQuery.sizeOf(context).width - 80)
                .clamp(0.0, 360.0)
                .toDouble(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Rx(() {
                  final mode = AppThemeController.mode;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const ListTile(
                        leading: Icon(Icons.palette_outlined, color: Color(0xFF07C160)),
                        title: Text('外观'),
                        subtitle: Text('选择应用主题'),
                      ),
                      for (final option in ThemeMode.values)
                        ListTile(
                          dense: true,
                          leading: Icon(
                            mode == option
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                            color: mode == option
                                ? const Color(0xFF07C160)
                                : Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                          title: Text(AppThemeController.label(option)),
                          selected: mode == option,
                          onTap: () {
                            if (mode == option) return;
                            LayerX.dismiss<void>(dialogContext);
                            unawaited(AppThemeController.setMode(option));
                          },
                        ),
                    ],
                  );
                }),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(
                    Icons.videocam_outlined,
                    color: Color(0xFF07C160),
                  ),
                  title: const Text('视频检测'),
                  subtitle: const Text('检测摄像头设备并预览画面'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    LayerX.dismiss<void>(dialogContext);
                    _showCameraPreview();
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                ListTile(
                  leading: const Icon(
                    Icons.logout_rounded,
                    color: Colors.red,
                  ),
                  title: const Text(
                    '退出登录',
                    style: TextStyle(color: Colors.red),
                  ),
                  onTap: () {
                    LayerX.dismiss<void>(dialogContext);
                    chat.disconnect();
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => LayerX.dismiss<void>(dialogContext),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }

  void _showProfileDialog() {
    LayerX.custom<void>(
      Builder(
        builder: (dialogContext) => Obx(() {
          final theme = Theme.of(dialogContext);
          final nickname = chat.nickname.value.trim().isEmpty
              ? chat.username.value
              : chat.nickname.value;
          final initial = nickname.isEmpty
              ? '?'
              : String.fromCharCode(nickname.runes.first);
          return AlertDialog(
            backgroundColor: theme.dialogBackgroundColor,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.6)),
            ),
            title: const Text('个人资料'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Text(
                      initial,
                      style: TextStyle(
                        color: theme.colorScheme.onPrimaryContainer,
                        fontSize: 28,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    nickname,
                    style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 18),
                  _profileInfoRow('用户 ID', chat.username.value),
                  _profileInfoRow(
                    '连接状态',
                    chat.connected.value ? '在线 · 已连接' : '未连接',
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: chat.username.value));
                  LayerX.toast('用户 ID 已复制', context: dialogContext);
                },
                child: const Text('复制用户 ID'),
              ),
              TextButton(
                onPressed: () => LayerX.dismiss<void>(dialogContext),
                child: const Text('关闭'),
              ),
            ],
          );
        }),
      ),
      barrierDismissible: true,
    );
  }

  Widget _profileInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  /// Windows 微信式通讯录侧栏：新的朋友、群聊和好友列表。
  Widget _desktopContactsPanel() {
    return Column(
      children: [
        Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          alignment: Alignment.centerLeft,
          decoration: const BoxDecoration(
            color: Color(0xFFF7F7F7),
            border: Border(bottom: BorderSide(color: Color(0xFFE5E5E5))),
          ),
          child: const Text('通讯录',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: TextField(
            controller: _mobileSearchController,
            onChanged: (value) => _mobileSearchQuery.value = value,
            decoration: InputDecoration(
              hintText: '搜索联系人',
              prefixIcon: const Icon(Icons.search, size: 19),
              isDense: true,
              filled: true,
              fillColor: const Color(0xFFEDEDED),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(vertical: 9),
            ),
          ),
        ),
        Expanded(
          child: Obx(() {
            final query = _mobileSearchQuery.value.trim().toLowerCase();
            final friends = chat.friends.where((friend) {
              final name = (friend['nickname'] ?? friend['user_id']).toString().toLowerCase();
              final id = friend['user_id'].toString().toLowerCase();
              return query.isEmpty || name.contains(query) || id.contains(query);
            }).toList();
            return MouseRegion(
              onEnter: (_) {
                if (mounted) setState(() => _contactsScrollbarHovered = true);
              },
              onExit: (_) {
                if (mounted) setState(() => _contactsScrollbarHovered = false);
              },
              child: Scrollbar(
                controller: _contactsScrollController,
                thumbVisibility: _contactsScrollbarHovered,
                child: ListView(
              controller: _contactsScrollController,
              children: [
                ListTile(
                  dense: true,
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFFA9D3B),
                    child: Icon(Icons.person_add_alt_1, color: Colors.white),
                  ),
                  title: const Text('新的朋友'),
                  trailing: chat.pendingRequests.isEmpty
                      ? const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB))
                      : _mobileUnreadBadge(chat.pendingRequests.length),
                  onTap: () => _desktopContactsSection.value = 'requests',
                ),
                const Divider(height: 1, indent: 68),
                ListTile(
                  dense: true,
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFF1485EE),
                    child: Icon(Icons.groups, color: Colors.white),
                  ),
                  title: const Text('群聊'),
                  subtitle: Text('${chat.privateGroups.length} 个群聊'),
                  trailing: const Icon(Icons.chevron_right, color: Color(0xFFBBBBBB)),
                  onTap: () => _desktopContactsSection.value = 'groups',
                ),
                const Divider(height: 1, indent: 68),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: InkWell(onTap: () => _desktopContactsSection.value = 'friends',
                    child: const Text('我的好友', style: TextStyle(fontSize: 12, color: Color(0xFF888888)))),
                ),
                if (friends.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('暂无匹配的好友',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Color(0xFF999999))),
                  ),
                ...friends.map((friend) {
                  final id = friend['user_id'].toString();
                  final name = (friend['nickname'] ?? id).toString();
                  return Column(
                    children: [
                      ListTile(
                        dense: true,
                        leading: _mobileAvatar(name, avatarUrl: friend['avatar_url']?.toString()),
                        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(id,
                            style: const TextStyle(fontSize: 11, color: Color(0xFF999999))),
                        trailing: Icon(Icons.circle, size: 8,
                            color: friend['online'] == true
                                ? const Color(0xFF07C160)
                                : const Color(0xFFCCCCCC)),
                        selected: _desktopContactProfileId.value == id,
                        onTap: () {
                          _desktopContactsSection.value = 'friends';
                          _desktopContactProfileId.value = id;
                          _mobileSearchQuery.value = '';
                          _mobileSearchController.clear();
                        },
                      ),
                      const Divider(height: 1, indent: 68),
                    ],
                  );
                }),
              ],
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showFriendRequestsDialog() {
    LayerX.custom<void>(
      Builder(builder: (dialogContext) => Dialog(
        child: SizedBox(
          width: 520,
          height: 480,
          child: Obx(() {
            final requests = chat.pendingRequests.map((request) => request).toList(growable: false);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 12, 14),
                  child: Row(
                    children: [
                      const Icon(Icons.person_add_alt_1_rounded, color: Color(0xFFE65A4F)),
                      const SizedBox(width: 10),
                      const Expanded(child: Text('新的朋友', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                      if (requests.isNotEmpty)
                        _mobileUnreadBadge(requests.length),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => LayerX.dismiss<void>(dialogContext),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: requests.isEmpty
                      ? const Center(child: Text('暂无待处理的好友申请', style: TextStyle(color: Color(0xFF999999))))
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: requests.length,
                          separatorBuilder: (_, _) => const Divider(height: 1, indent: 68),
                          itemBuilder: (context, index) {
                            final request = requests[index];
                            final id = request['user_id']?.toString() ?? '';
                            final name = (request['nickname'] ?? id).toString();
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  _mobileAvatar(name, radius: 23),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                        const SizedBox(height: 4),
                                        Text(id, style: const TextStyle(fontSize: 12, color: Color(0xFF999999))),
                                      ],
                                    ),
                                  ),
                                  OutlinedButton(
                                    onPressed: id.isEmpty ? null : () => chat.rejectFriendRequest(id),
                                    child: const Text('拒绝'),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    onPressed: id.isEmpty ? null : () => chat.acceptFriendRequest(id),
                                    child: const Text('接受'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          }),
        ),
      ),
    ));
  }

  /// 微信式好友资料页：选择好友后先展示资料，再由用户决定发消息或通话。
  Widget _desktopContactsCollection(String title, List<Widget> items, String empty) {
    return Container(
      color: const Color(0xFFF7F7F7),
      alignment: Alignment.topCenter,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 56),
        children: [
          Center(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const Divider(height: 32),
              if (items.isEmpty) Padding(padding: const EdgeInsets.all(24),
                child: Text(empty, textAlign: TextAlign.center))
              else ...items,
            ]),
          )),
        ],
      ),
    );
  }

  Widget _desktopGroupContactCard({
    required String name,
    required String description,
    required VoidCallback onEnter,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(children: [
          _mobileAvatar(name, group: true, radius: 25),
          const SizedBox(width: 14),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
              const SizedBox(height: 5),
              Text(description, style: const TextStyle(color: Color(0xFF888888))),
            ],
          )),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF07C160)),
            onPressed: onEnter,
            child: const Text('进入群聊'),
          ),
        ]),
      ),
    );
  }

  Widget _desktopContactProfile() {
    return Obx(() {
      final section = _desktopContactsSection.value;
      if (section == 'requests') return _desktopContactsCollection(
        '新的朋友',
        chat.pendingRequests.map((request) {
          final id = (request['user_id'] ?? '').toString();
          final name = (request['nickname'] ?? id).toString();
          return ListTile(
            leading: _mobileAvatar(name), title: Text(name), subtitle: Text(id),
            trailing: Wrap(children: [
              TextButton(onPressed: () => chat.acceptFriendRequest(id), child: const Text('接受')),
              TextButton(onPressed: () => chat.rejectFriendRequest(id), child: const Text('拒绝')),
            ]),
          );
        }).toList(),
        '暂无新的好友申请',
      );
      if (section == 'groups') return _desktopContactsCollection(
        '群聊',
        [
          _desktopGroupContactCard(
            name: chat.publicGroupName.value,
            description: '公共群聊',
            onEnter: () { chat.selectGroup(); _desktopTab.value = 0; },
          ),
          ...chat.privateGroups.value.map((group) {
            final id = (group['group_id'] ?? '').toString();
            final name = (group['name'] ?? id).toString();
            return _desktopGroupContactCard(
              name: name,
              description: '私有群聊',
              onEnter: () { chat.selectFriend(id); _desktopTab.value = 0; },
            );
          }),
        ],
        '暂无群聊',
      );
      final id = _desktopContactProfileId.value;
      if (id == null || id.isEmpty) {
        return const Center(
          child: Text('选择一个联系人查看资料',
              style: TextStyle(color: Color(0xFF999999), fontSize: 15)),
        );
      }

      final matches = chat.friends.where(
        (friend) => friend['user_id'].toString() == id,
      );
      if (matches.isEmpty) {
        return const Center(
          child: Text('该好友资料暂不可用',
              style: TextStyle(color: Color(0xFF999999), fontSize: 15)),
        );
      }

      final friend = matches.first;
      final name = (friend['nickname'] ?? id).toString();
      final online = friend['online'] == true;

      return Container(
        color: Colors.white,
        alignment: Alignment.topCenter,
        child: MouseRegion(
          onEnter: (_) {
            if (mounted) setState(() => _contactProfileScrollbarHovered = true);
          },
          onExit: (_) {
            if (mounted) setState(() => _contactProfileScrollbarHovered = false);
          },
          child: Scrollbar(
            controller: _contactProfileScrollController,
            thumbVisibility: _contactProfileScrollbarHovered,
            child: SingleChildScrollView(
          controller: _contactProfileScrollController,
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 56),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _mobileAvatar(name, radius: 42, avatarUrl: friend['avatar_url']?.toString()),
                    const SizedBox(width: 22),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name,
                              style: const TextStyle(
                                  fontSize: 23, fontWeight: FontWeight.w600,
                                  color: Color(0xFF191919))),
                          const SizedBox(height: 10),
                          Text('GroupIM ID：$id',
                              style: const TextStyle(
                                  fontSize: 14, color: Color(0xFF777777))),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Icon(Icons.circle, size: 9,
                                  color: online
                                      ? const Color(0xFF07C160)
                                      : const Color(0xFFBDBDBD)),
                              const SizedBox(width: 7),
                              Text(online ? '在线' : '离线',
                                  style: const TextStyle(
                                      fontSize: 13, color: Color(0xFF777777))),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 34),
                const Divider(color: Color(0xFFEDEDED)),
                const SizedBox(height: 18),
                const Text('个人信息',
                    style: TextStyle(
                        fontSize: 14, color: Color(0xFF888888),
                        fontWeight: FontWeight.w500)),
                const SizedBox(height: 18),
                _desktopProfileInfoRow('昵称', name),
                _desktopProfileInfoRow('GroupIM ID', id),
                _desktopProfileInfoRow('状态', online ? '在线' : '离线'),
                if ((friend['gender'] ?? '').toString().isNotEmpty)
                  _desktopProfileInfoRow('性别', friend['gender'].toString()),
                if ((friend['region'] ?? '').toString().isNotEmpty)
                  _desktopProfileInfoRow('地区', friend['region'].toString()),
                if ((friend['signature'] ?? '').toString().isNotEmpty)
                  _desktopProfileInfoRow('个性签名', friend['signature'].toString()),
                const SizedBox(height: 42),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF07C160),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 14),
                      ),
                      onPressed: () {
                        chat.selectFriend(id);
                        _desktopTab.value = 0;
                      },
                      icon: const Icon(Icons.chat_bubble_outline, size: 19),
                      label: const Text('发信息'),
                    ),
                    const SizedBox(width: 14),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: online
                            ? const Color(0xFF333333)
                            : const Color(0xFFAAAAAA),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 14),
                      ),
                      onPressed: online ? () => chat.startCall(id) : null,
                      icon: const Icon(Icons.call_outlined, size: 19),
                      label: const Text('语音通话'),
                    ),
                    const SizedBox(width: 14),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: online
                            ? const Color(0xFF333333)
                            : const Color(0xFFAAAAAA),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 20, vertical: 14),
                      ),
                      onPressed: online
                          ? () => chat.startCall(id, video: true)
                          : null,
                      icon: const Icon(Icons.videocam_outlined, size: 19),
                      label: const Text('视频通话'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          ),
          ),
        ),
      );
    });
  }

  Widget _desktopProfileInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(label,
                style: const TextStyle(
                    fontSize: 14, color: Color(0xFF888888))),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(
                    fontSize: 14, color: Color(0xFF333333))),
          ),
        ],
      ),
    );
  }

  Widget friendPanel() {
    return Column(
      children: [
        Expanded(
          child: Obx(() {
            final selectedId = chat.selectedFriend.value;
            final groupSelected = selectedId == groupPeerId;
            final unreadMap = chat.unread.value;
            final visibleFriends = chat.conversationFriends;

            return MouseRegion(
              onEnter: (_) {
                if (mounted) setState(() => _conversationScrollbarHovered = true);
              },
              onExit: (_) {
                if (mounted) setState(() => _conversationScrollbarHovered = false);
              },
              child: Scrollbar(
                controller: _conversationScrollController,
                thumbVisibility: _conversationScrollbarHovered,
                child: ListView(
              controller: _conversationScrollController,
              children: [
                // 公共群聊
                _chatTargetTile(
                  context: context,
                  selected: groupSelected,
                  title: '公共群聊',
                  subtitleWidget: const Text(
                    '所有在线用户可见',
                    style: TextStyle(fontSize: 12),
                  ),
                  leading: CircleAvatar(
                    radius: 18,
                    backgroundColor: Theme.of(context)
                        .colorScheme
                        .primaryContainer,
                    child: const Icon(Icons.groups, size: 20),
                  ),
                  unreadCount: 0,
                  onTap: () => _selectAndClose(chat.selectGroup),
                ),
                const Divider(height: 1),
                if (chat.groupInvites.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text('群组邀请', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  ...chat.groupInvites.map((invite) {
                    final id = invite['group_id'].toString();
                    final name = (invite['name'] ?? id).toString();
                    final from = (invite['from_id'] ?? '').toString();
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.mark_email_unread_outlined),
                      title: Text(name),
                      subtitle: Text('邀请人：$from'),
                      trailing: IconButton(
                        tooltip: '接受邀请',
                        onPressed: () => chat.acceptGroupInvite(id),
                        icon: const Icon(Icons.check_circle_outline),
                      ),
                    );
                  }),
                  const Divider(height: 1),
                ],
                if (chat.privateGroups.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text('我的私有群组',
                              style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                        IconButton(
                          tooltip: '刷新群组',
                          onPressed: chat.requestPrivateGroups,
                          icon: const Icon(Icons.refresh, size: 18),
                        ),
                      ],
                    ),
                  ),
                  ...chat.privateGroups.map((group) {
                    final id = group['group_id'].toString();
                    final name = (group['name'] ?? id).toString();
                    final owner = (group['owner_id'] ?? '').toString();
                    final selected = selectedId == id;
                    return ListTile(
                      dense: true,
                      selected: selected,
                      leading: CircleAvatar(
                        radius: 18,
                        child: const Icon(Icons.groups_2_outlined, size: 19),
                      ),
                      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(owner == chat.username.value ? '群主' : '私有群组'),
                      onTap: () => _selectAndClose(() => chat.selectFriend(id)),
                      trailing: PopupMenuButton<String>(
                        tooltip: '群组操作',
                        onSelected: (action) {
                          if (action == 'invite') {
                            _showInviteToGroupDialog(id);
                          } else if (action == 'members') {
                            _showGroupMembersDialog(id);
                          } else if (action == 'leave') {
                            chat.leavePrivateGroup(id);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'members', child: Text('成员与权限')),
                          PopupMenuItem(value: 'invite', child: Text('邀请成员')),
                          PopupMenuItem(value: 'leave', child: Text('退出群组')),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 1),
                ],
                if (visibleFriends.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      '暂无好友\n通过右上角添加好友，好友通过申请后会显示在这里',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey, height: 1.6),
                    ),
                  )
                else
                  ...visibleFriends.map((friend) {
                    final id = friend['user_id'].toString();
                    final name = (friend['nickname'] ?? id).toString();
                    final isOnline = friend['online'] == true;
                    final selected = selectedId == id;
                    final count = unreadMap[id] ?? 0;

                    return _chatTargetTile(
                      context: context,
                      selected: selected,
                      title: name,
                      subtitleWidget: Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 8,
                            color: isOnline
                                ? const Color(0xFF07C160)
                                : const Color(0xFFB8BEC8),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            isOnline ? '在线' : '离线',
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFF8993A3),
                            ),
                          ),
                        ],
                      ),
                      leading: CircleAvatar(
                        radius: 18,
                        child: Text(name.isNotEmpty ? name[0] : '?'),
                      ),
                      unreadCount: count,
                      onTap: () => _selectAndClose(() => chat.selectFriend(id)),
                      trailing: PopupMenuButton<String>(
                        tooltip: '会话操作',
                        onSelected: (action) async {
                          if (action == 'hide') {
                            final confirmed = await LayerX.confirm(
                              '将从消息列表中移除与“$name”的会话。好友仍保留在通讯录中，不会解除好友关系。',
                              context: context,
                              title: '从消息列表移除？',
                              yesText: '移除',
                              noText: '取消',
                              barrierDismissible: true,
                            );
                            if (confirmed == true) {
                              await chat.hideConversationLocally(id);
                            }
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'hide', child: Text('从消息列表移除')),
                        ],
                      ),
                    );
                  }),
              ],
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  void _showAddFriendDialog() {
    final controller = TextEditingController();
    Map<String, dynamic>? result;
    String? error;
    bool busy = false;
    bool disposed = false;
    var generation = 0;
    LayerX.custom<void>(
      Builder(builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> search() async {
            if (busy) return;
            final current = ++generation;
            setDialogState(() { busy = true; error = null; result = null; });
            try {
              final user = await chat.searchFriend(controller.text);
              if (!disposed && current == generation) setDialogState(() => result = user);
            } catch (e) {
              if (!disposed && current == generation) setDialogState(() => error = e.toString().replaceFirst('Exception: ', ''));
            } finally {
              if (!disposed && current == generation) setDialogState(() => busy = false);
            }
          }
          Future<void> add() async {
            final id = result?['user_id']?.toString() ?? '';
            if (id.isEmpty || busy) return;
            setDialogState(() { busy = true; error = null; });
            try {
              await chat.sendVerifiedFriendRequest(id);
              if (!disposed) LayerX.dismiss<void>(dialogContext);
              if (mounted) LayerX.toast('好友申请已发送', context: context);
            } catch (e) {
              if (!disposed) setDialogState(() => error = e.toString().replaceFirst('Exception: ', ''));
            } finally {
              if (!disposed) setDialogState(() => busy = false);
            }
          }
          final id = result?['user_id']?.toString() ?? '';
          final relation = result?['relation'];
          return Material(
  color: Theme.of(context).dialogBackgroundColor,
  borderRadius: BorderRadius.circular(16),
  clipBehavior: Clip.antiAlias,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('添加好友'),
          const SizedBox(height: 16),
          SizedBox(
                    width: 360,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(
                        controller: controller, autofocus: true, enabled: !busy,
                        decoration: const InputDecoration(labelText: '微信号 / 用户 ID', hintText: '输入完整的用户 ID'),
                        onChanged: (_) { generation++; setDialogState(() { result = null; error = null; busy = false; }); },
                        onSubmitted: (_) => search(),
                      ),
                      const SizedBox(height: 12),
                      if (busy) const LinearProgressIndicator(),
                      if (error != null) Text(error!, style: const TextStyle(color: Colors.red)),
                      if (result != null) ListTile(
                        leading: CircleAvatar(child: Text((result!['nickname']?.toString().isNotEmpty == true ? result!['nickname'].toString() : id).substring(0, 1))),
                        title: Text(result!['nickname']?.toString() ?? id),
                        subtitle: Text('用户 ID：$id'),
                      ),
                      if (relation == 'friend') const Text('你们已经是好友'),
                      if (relation == 'self') const Text('这是你自己'),
                      if (relation == 'incoming') const Text('对方已向你发送好友申请，请在新的朋友中处理'),
                    ]),
                  ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
                    TextButton(onPressed: () => LayerX.dismiss(dialogContext), child: const Text('取消')),
                    if (result == null)
                      FilledButton(onPressed: busy ? null : search, child: const Text('搜索'))
                    else if (relation == 'none')
                      FilledButton(onPressed: busy ? null : add, child: const Text('添加到通讯录')),
                  ],
          ),
        ],
      ),
    ),
  ),
);
        },
      ),
    )).whenComplete(() { disposed = true; controller.dispose(); });
  }

  void _showCreateGroupDialog() {
    final controller = TextEditingController();
    LayerX.custom<void>(
      Builder(builder: (dialogContext) => Material(
  color: Theme.of(context).dialogBackgroundColor,
  borderRadius: BorderRadius.circular(16),
  clipBehavior: Clip.antiAlias,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('创建私有群组'),
          const SizedBox(height: 16),
          TextField(
                controller: controller,
                autofocus: true,
                maxLength: 40,
                decoration: const InputDecoration(labelText: '群组名称'),
                onSubmitted: (_) {
                  chat.createPrivateGroup(controller.text);
                  LayerX.dismiss<void>(dialogContext);
                },
              ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
                TextButton(
                  onPressed: () => LayerX.dismiss<void>(dialogContext),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    chat.createPrivateGroup(controller.text);
                    LayerX.dismiss<void>(dialogContext);
                  },
                  child: const Text('创建'),
                ),
              ],
          ),
        ],
      ),
    ),
  ),
),
    )).whenComplete(controller.dispose);
  }

  Widget _desktopPublicGroupInfoPanel() {
    return Container(
      width: 260,
      decoration: const BoxDecoration(
        color: Color(0xFFF7F7F7),
        border: Border(left: BorderSide(color: Color(0xFFE5E5E5))),
      ),
      child: Obx(() {
        final members = <Map<String, dynamic>>[
          {'user_id': chat.username.value, 'nickname': chat.nickname.value, 'avatar_url': chat.profile.value['avatar_url']},
          ...chat.publicGroupMembers.value,
        ];
        final query = _desktopGroupMemberQuery.trim().toLowerCase();
        final filtered = members.where((member) {
          final id = (member['user_id'] ?? '').toString().toLowerCase();
          final name = (member['nickname'] ?? '').toString().toLowerCase();
          return query.isEmpty || id.contains(query) || name.contains(query);
        }).toList();
        final visible = query.isNotEmpty || _desktopGroupMembersExpanded
            ? filtered
            : filtered.take(12).toList();
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              decoration: InputDecoration(
                hintText: '搜索群成员',
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
              ),
              onChanged: (value) => setState(() => _desktopGroupMemberQuery = value),
            ),
            const SizedBox(height: 16),
            Text('当前在线 ${members.length} 人',
                style: const TextStyle(fontSize: 12, color: Color(0xFF8993A3))),
            const SizedBox(height: 12),
            if (chat.publicGroupMembersLoading.value && members.length == 1)
              const Center(child: CircularProgressIndicator())
            else if (visible.isEmpty)
              const Center(child: Text('未找到成员'))
            else
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: visible.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 4, childAspectRatio: 0.72,
                  crossAxisSpacing: 4, mainAxisSpacing: 8,
                ),
                itemBuilder: (_, index) {
                  final member = visible[index];
                  final id = (member['user_id'] ?? '').toString();
                  final name = (member['nickname'] ?? id).toString();
                  return Tooltip(
                    message: id,
                    child: Column(children: [
                      Stack(children: [
                        CircleAvatar(
                          radius: 21,
                          backgroundColor: const Color(0xFFE7F3EA),
                          backgroundImage: (member['avatar_url']?.toString().isNotEmpty ?? false)
                              ? NetworkImage(Uri.parse(httpBase).resolve(member['avatar_url'].toString()).toString())
                              : null,
                          child: (member['avatar_url']?.toString().isNotEmpty ?? false)
                              ? null
                              : Text(name.isEmpty ? '?' : name.characters.first),
                        ),
                        const Positioned(right: 0, bottom: 0,
                          child: CircleAvatar(radius: 4, backgroundColor: Color(0xFF07C160))),
                      ]),
                      const SizedBox(height: 4),
                      Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11)),
                    ]),
                  );
                },
              ),
            if (query.isEmpty && filtered.length > 12)
              TextButton(
                onPressed: () => setState(() =>
                    _desktopGroupMembersExpanded = !_desktopGroupMembersExpanded),
                child: Text(_desktopGroupMembersExpanded ? '收起' : '查看更多'),
              ),
            const Divider(height: 32),
            const Text('群聊名称', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            ListTile(dense: true, contentPadding: EdgeInsets.zero,
              title: Text(chat.publicGroupName.value), trailing: const Icon(Icons.chevron_right),
              onTap: () => _editPublicGroupField(false)),
            const Divider(height: 32),
            const Text('群公告', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            ListTile(dense: true, contentPadding: EdgeInsets.zero,
              title: Text(chat.publicGroupAnnouncement.value.isEmpty ? '暂无群公告' : chat.publicGroupAnnouncement.value),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editPublicGroupField(true)),
          ],
        );
      }),
    );
  }

  Future<void> _editPublicGroupField(bool announcement) async {
    final controller = TextEditingController(
      text: announcement ? chat.publicGroupAnnouncement.value : chat.publicGroupName.value);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(announcement ? '修改群公告' : '修改群名称'),
        content: TextField(controller: controller, autofocus: true,
          maxLines: announcement ? 6 : 1,
          maxLength: announcement ? 1000 : 64),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
          TextButton(onPressed: () {
            final value = controller.text.trim();
            if (announcement || value.isNotEmpty) Navigator.pop(dialogContext, value);
          }, child: const Text('保存')),
        ],
      ),
    );
    controller.dispose();
    if (result == null) return;
    chat.updatePublicGroupInfo(
      announcement ? chat.publicGroupName.value : result,
      announcement ? result : chat.publicGroupAnnouncement.value);
  }

  void _showPublicGroupMembers() {
    chat.requestPublicGroupMembers();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('公共群聊 · 群成员'),
        content: SizedBox(
          width: 360,
          height: 420,
          child: Obx(() {
            final members = chat.publicGroupMembers;
            if (chat.publicGroupMembersLoading.value && members.isEmpty) {
              return const Center(child: CircularProgressIndicator());
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('当前在线 ${members.length + 1} 人',
                    style: Theme.of(dialogContext).textTheme.bodySmall),
                const SizedBox(height: 8),
                ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.person)),
                  title: Text(chat.nickname.value),
                  subtitle: Text('${chat.username.value} · 我'),
                ),
                Expanded(
                  child: GridView.builder(
                    itemCount: members.length + 1,
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 4, childAspectRatio: 0.9,
                      crossAxisSpacing: 8, mainAxisSpacing: 8,
                    ),
                    itemBuilder: (_, index) {
                      final member = index == 0 ? <String, dynamic>{
                        'nickname': chat.nickname.value, 'user_id': chat.username.value,
                      } : members[index - 1];
                      final id = (member['user_id'] ?? '').toString();
                      final nickname = (member['nickname'] ?? id).toString();
                      return Tooltip(
                        message: id,
                        child: Column(children: [
                          Stack(children: [
                            CircleAvatar(
                              radius: 25,
                              backgroundColor: const Color(0xFFE7F3EA),
                              child: Text(nickname.isEmpty ? '?' : nickname.substring(0, 1),
                                  style: const TextStyle(fontSize: 20)),
                            ),
                            const Positioned(right: 0, bottom: 0,
                              child: CircleAvatar(radius: 5, backgroundColor: Color(0xFF07C160))),
                          ]),
                          const SizedBox(height: 5),
                          Text(nickname, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12)),
                        ]),
                      );
                    },
                  ),
                ),
              ],
            );
          }),
        ),
        actions: [
          TextButton.icon(
            onPressed: chat.requestPublicGroupMembers,
            icon: const Icon(Icons.refresh),
            label: const Text('刷新'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showGroupMembersDialog(String groupId) {
    chat.requestGroupMembers(groupId);
    LayerX.custom<void>(
      Builder(builder: (dialogContext) => Material(
  color: Theme.of(context).dialogBackgroundColor,
  borderRadius: BorderRadius.circular(16),
  clipBehavior: Clip.antiAlias,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('群成员与权限'),
          const SizedBox(height: 16),
          SizedBox(
                width: 420,
                child: Obx(() {
                  if (chat.groupMembersGroupId.value != groupId) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (chat.groupMemberRows.isEmpty) {
                    return const Text('暂无成员信息或无权查看');
                  }
                  return ListView(
                    shrinkWrap: true,
                    children: chat.groupMemberRows.map((member) {
                      final id = member['user_id'].toString();
                      final name = (member['nickname'] ?? id).toString();
                      final role = (member['role'] ?? 'member').toString();
                      final isSelf = id == chat.username.value;
                      return ListTile(
                        dense: true,
                        leading: _mobileAvatar(name, avatarUrl: member['avatar_url']?.toString(), radius: 18),
                        title: Text(name),
                        subtitle: Text('$id · $role'),
                        trailing: isSelf
                            ? null
                            : PopupMenuButton<String>(
                                onSelected: (action) {
                                  if (action == 'admin' || action == 'member') {
                                    chat.setGroupRole(groupId, id, action);
                                  } else if (action == 'kick') {
                                    chat.kickGroupMember(groupId, id);
                                  } else if (action == 'owner') {
                                    chat.transferGroupOwnership(groupId, id);
                                  }
                                },
                                itemBuilder: (_) => [
                                  if (role != 'owner') ...[
                                    const PopupMenuItem(
                                      value: 'admin', child: Text('设为管理员')),
                                    const PopupMenuItem(
                                      value: 'member', child: Text('设为普通成员')),
                                    const PopupMenuItem(
                                      value: 'kick', child: Text('移出群组')),
                                  ],
                                  if (chat.privateGroups.value.any((g) =>
                                      g['group_id'] == groupId &&
                                      g['owner_id'] == chat.username.value))
                                    const PopupMenuItem(
                                      value: 'owner', child: Text('转让群主')),
                                ],
                              ),
                      );
                    }).toList(),
                  );
                }),
              ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
                TextButton(
                  onPressed: () => LayerX.dismiss<void>(dialogContext),
                  child: const Text('关闭'),
                ),
              ],
          ),
        ],
      ),
    ),
  ),
),
    ));
  }

  void _showInviteToGroupDialog(String groupId) {
    final query = TextEditingController();
    final selected = <String>{};
    LayerX.custom<void>(
      Builder(builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final q = query.text.trim().toLowerCase();
          final friends = chat.friends.where((friend) {
            final id = (friend['user_id'] ?? '').toString();
            final name = (friend['nickname'] ?? id).toString();
            return q.isEmpty || id.toLowerCase().contains(q) ||
                name.toLowerCase().contains(q);
          }).toList();
          return AlertDialog(
            title: const Text('从通讯录邀请好友'),
            content: SizedBox(width: 420, height: 420,
              child: Column(children: [
                TextField(controller: query,
                  decoration: const InputDecoration(hintText: '搜索好友'),
                  onChanged: (_) => setDialogState(() {})),
                Expanded(child: ListView(
                  children: [
                    if (friends.isEmpty) const ListTile(title: Text('没有匹配的好友')),
                    ...friends.map((friend) {
                      final id = (friend['user_id'] ?? '').toString();
                      return CheckboxListTile(
                        value: selected.contains(id),
                        title: Text((friend['nickname'] ?? id).toString()),
                        subtitle: Text(id),
                        onChanged: (checked) => setDialogState(() {
                          if (checked == true) { selected.add(id); }
                          else { selected.remove(id); }
                        }),
                      );
                    }),
                  ],
                )),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => LayerX.dismiss<void>(dialogContext),
                child: const Text('取消')),
              FilledButton(onPressed: selected.isEmpty ? null : () {
                for (final id in selected) { chat.inviteToGroup(groupId, id); }
                LayerX.dismiss<void>(dialogContext);
              }, child: Text('邀请（${selected.length}）')),
            ],
          );
        },
      )),
    ).whenComplete(query.dispose);
  }

  /// 右侧聊天对象：选中时左侧色条 + 背景高亮 + 勾选
  Widget _chatTargetTile({
    required BuildContext context,
    required bool selected,
    required String title,
    required Widget subtitleWidget,
    required Widget leading,
    required int unreadCount,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: selected
          ? DesktopWindowTheme.selectedItemColor
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: Colors.transparent,
                width: 0,
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      const SizedBox(height: 2),
                      subtitleWidget,
                    ],
                  ),
                ),
                if (unreadCount > 0 && !selected)
                  Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF07C160),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      unreadCount > 99 ? '99+' : '$unreadCount',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                ?trailing,
                if (selected && trailing == null)
                  Icon(Icons.check_circle, color: scheme.primary, size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================
// 消息内容：文本 / 图片 / 视频
// ============================================================

class MessageContent extends StatelessWidget {
  final ChatMessage item;
  final String token;
  const MessageContent({super.key, required this.item, required this.token});

  @override
  Widget build(BuildContext context) {
    switch (item.kind) {
      case MsgKind.image:
        return ImageBubble(url: item.mediaUrl, token: token);
      case MsgKind.video:
        return VideoBubble(url: item.mediaUrl, token: token);
      case MsgKind.file:
        return FileBubble(
          url: item.mediaUrl,
          name: item.fileName,
          size: item.fileSize,
          token: token,
        );
      case MsgKind.voice:
        return VoiceBubble(url: item.mediaUrl, seconds: item.voiceSeconds, token: token);
      case MsgKind.text:
        return Text(item.message);
    }
  }
}

class ImageBubble extends StatelessWidget {
  final String url;
  final String token;
  const ImageBubble({super.key, required this.url, required this.token});

  Widget _error() => const SizedBox(
    width: 200,
    height: 120,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.broken_image_outlined, size: 32),
          SizedBox(height: 4),
          Text('图片加载失败', style: TextStyle(fontSize: 12)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 700;

    return GestureDetector(
      onTap: () {
        LayerX.custom<void>(
      Builder(builder: (_) => ColoredBox(
      color: Colors.black,
      child: Stack(
              children: [
                Positioned.fill(
                  child: InteractiveViewer(
                    minScale: 0.5,
                    maxScale: 5,
                    child: Center(
                      child: Image.network(
                        url,
                        headers: {'Authorization': 'Bearer $token'},
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => _error(),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: SafeArea(
                    child: IconButton(
                      color: Colors.white,
                      icon: const Icon(Icons.close),
                      onPressed: () => LayerX.dismiss<void>(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ));
      },
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isWide ? 260 : 220,
            maxHeight: isWide ? 300 : 240,
          ),
          child: Image.network(
            url,
            headers: {'Authorization': 'Bearer $token'},
            fit: BoxFit.contain,
            loadingBuilder: (context, child, progress) {
              if (progress == null) return child;
              final total = progress.expectedTotalBytes;
              return SizedBox(
                width: 200,
                height: 120,
                child: Center(
                  child: CircularProgressIndicator(
                    value: total == null
                        ? null
                        : progress.cumulativeBytesLoaded / total,
                  ),
                ),
              );
            },
            errorBuilder: (_, _, _) => _error(),
          ),
        ),
      ),
    );
  }
}

class VideoBubble extends StatelessWidget {
  final String url;
  final String token;
  const VideoBubble({super.key, required this.url, required this.token});

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 700;

    return GestureDetector(
      onTap: () {
        LayerX.custom<void>(
      Builder(builder: (_) => VideoPlayerDialog(url: url, token: token),
        ));
      },
      child: Container(
        width: isWide ? 240 : 200,
        height: isWide ? 150 : 120,
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.play_circle_fill, size: 52, color: Colors.white),
            SizedBox(height: 6),
            Text(
              '视频，点击播放',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class VideoPlayerDialog extends StatefulWidget {
  final String url;
  final String token;
  const VideoPlayerDialog({super.key, required this.url, required this.token});

  @override
  State<VideoPlayerDialog> createState() => _VideoPlayerDialogState();
}

class _VideoPlayerDialogState extends State<VideoPlayerDialog> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);
  final _error = RxState<String?>(null);
  StreamSubscription? _errorSub;

  @override
  void initState() {
    super.initState();
    _errorSub = _player.stream.error.listen((e) {
      _error.value = '播放失败：$e';
    });
    _player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    _player.dispose();
    _error.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: Obx(() => _error.value != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error.value!,
                        style: const TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : Video(controller: _controller)),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => LayerX.dismiss<void>(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// 文件消息：点击用系统浏览器/默认程序下载
// ============================================================

class FileBubble extends StatelessWidget {
  final String url;
  final String name;
  final int size;
  final String token;
  const FileBubble({
    super.key,
    required this.url,
    required this.name,
    required this.size,
    required this.token,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        try {
          final response = await http.get(
            Uri.parse(url),
            headers: {'Authorization': 'Bearer $token'},
          );
          if (response.statusCode != 200) {
            debugPrint('文件下载失败：HTTP ${response.statusCode}');
            return;
          }
          final location = await getSaveLocation(suggestedName: name);
          if (location == null) return;
          final output = XFile.fromData(response.bodyBytes, name: name);
          await output.saveTo(location.path);
        } catch (e) {
          debugPrint('文件下载失败：$e');
        }
      },
      child: SizedBox(
        width: 240,
        child: Row(
          children: [
            const Icon(Icons.insert_drive_file_outlined, size: 40),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    size > 0 ? '${fmtSize(size)} · 点击下载' : '点击下载',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// 语音消息：点击播放 / 再点停止，同一时间只播放一条
// ============================================================

class VoiceBubble extends StatefulWidget {
  final String url;
  final int seconds;
  final String token;
  const VoiceBubble({
    super.key,
    required this.url,
    required this.seconds,
    required this.token,
  });

  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  static _VoiceBubbleState? _current;

  Player? _player;
  StreamSubscription? _sub;
  final _playing = false.rx;

  Future<void> _stop() async {
    await _player?.stop();
    _playing.value = false;
  }

  Future<void> _toggle() async {
    if (_playing.value) {
      await _stop();
      return;
    }
    if (_current != null && _current != this) {
      await _current!._stop();
    }
    final player = _player ??= Player();
    _sub ??= player.stream.completed.listen((done) {
      if (done) _playing.value = false;
    });
    _current = this;
    await player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
    _playing.value = true;
  }

  @override
  void dispose() {
    if (_current == this) _current = null;
    _sub?.cancel();
    _player?.dispose();
    _playing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = (90 + widget.seconds * 3).clamp(90, 220).toDouble();
    return InkWell(
      onTap: _toggle,
      child: SizedBox(
        width: width,
        child: Row(
          children: [
            Obx(() => Icon(
              _playing.value ? Icons.stop_circle_outlined : Icons.play_circle_outline,
              size: 28,
            )),
            const SizedBox(width: 8),
            Text('${widget.seconds}″'),
          ],
        ),
      ),
    );
  }
}
