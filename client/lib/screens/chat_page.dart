import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
// Flutter's current stable SDK marks this compatibility import deprecated.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:rxflare/rxflare.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/app_config.dart';
import '../models/chat_message.dart';
import '../controllers/chat_controller.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key});

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final chat = ChatController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  final nicknameController = TextEditingController();
  bool registerMode = false;
  final messageController = TextEditingController();
  bool voiceMode = false; // true：显示“按住 说话”
  double _downY = 0;

  /// 宽屏（桌面 / 平板横屏）阈值
  bool get _isWide => MediaQuery.sizeOf(context).width >= 700;

  bool get _isIOS => Theme.of(context).platform == TargetPlatform.iOS;

  @override
  void dispose() {
    chat.dispose();
    usernameController.dispose();
    passwordController.dispose();
    nicknameController.dispose();
    messageController.dispose();
    super.dispose();
  }

  void send() {
    chat.sendMessage(messageController.text);
    messageController.clear();
  }

  /// 选择聊天对象后，窄屏自动关闭 Drawer
  void _selectAndClose(VoidCallback select) {
    select();
    if (!_isWide) {
      _scaffoldKey.currentState?.closeDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        title: const Text('局域网即时通讯'),
        // 窄屏登录后显示菜单按钮打开在线列表
        leading: Rx(() {
          if (!chat.loggedIn.value || _isWide) return const SizedBox.shrink();
          return IconButton(
            icon: const Icon(Icons.menu),
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
          );
        }),
        actions: [
          IconButton(
            tooltip: '退出登录',
            onPressed: chat.disconnect,
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      // 窄屏用 Drawer 放好友列表
      drawer: Rx(() {
        if (!chat.loggedIn.value || _isWide) return const SizedBox.shrink();
        return Drawer(
          width: math.min(300, MediaQuery.sizeOf(context).width * 0.82),
          child: SafeArea(child: friendPanel()),
        );
      }),
      body: Rx(() {
        if (!chat.loggedIn.value) {
          return loginView();
        }
        return chatView();
      }),
    );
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
              if (registerMode) ...[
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
                    if (registerMode) {
                      final nickname = nicknameController.text.trim();
                      if (nickname.isEmpty) {
                        chat.status.value = '请输入昵称';
                        return;
                      }
                      chat.register(name, password, nickname);
                    } else {
                      chat.login(name, password);
                    }
                  },
                  child: Text(registerMode ? '注册并登录' : '登录'),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => registerMode = !registerMode),
                child: Text(registerMode ? '已有账号？返回登录' : '没有账号？立即注册'),
              ),
              const SizedBox(height: 8),
              Obx(() => Text(chat.status.value)),
           ],
          ),
        ),
      ),
    );
  }
Widget chatView() {
  final isWide = _isWide;

  return Stack(
    children: [
      Column(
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
                      Expanded(
                        child: Column(
                          children: [
                            Expanded(child: messageList()),
                            messageInput(),
                          ],
                        ),
                      ),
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
                : Column(
                    children: [
                      Expanded(child: messageList()),
                      messageInput(),
                    ],
                  ),
          ),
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
      return ListView.builder(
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

          return Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              constraints: BoxConstraints(maxWidth: maxBubbleW),
              margin: const EdgeInsets.symmetric(vertical: 5),
              padding: EdgeInsets.all(_isWide ? 11 : 10),
              decoration: BoxDecoration(
                color: mine
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(_isIOS ? 18 : 12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    mine ? '我' : item.from,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 4),
                  MessageContent(item: item, token: chat.token.value),
                ],
              ),
            ),
          );
        },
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

    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(top: BorderSide(color: theme.dividerColor)),
        ),
        padding: EdgeInsets.fromLTRB(isWide ? 12 : 8, 8, isWide ? 12 : 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上：输入框 / 按住说话
            if (voiceMode)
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
                  voiceMode ? Icons.keyboard_alt_outlined : Icons.mic_none,
                  voiceMode ? '切换为文字输入' : '发送语音',
                  () => setState(() => voiceMode = !voiceMode),
                ),
                if (!voiceMode) ...[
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
    );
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

  Widget friendPanel() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 6, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '好友与在线用户',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                tooltip: '添加好友',
                onPressed: _showAddFriendDialog,
                icon: const Icon(Icons.person_add_alt_1),
              ),
              IconButton(
                tooltip: '创建私有群组',
                onPressed: _showCreateGroupDialog,
                icon: const Icon(Icons.group_add_outlined),
              ),
              IconButton(
                tooltip: '刷新在线列表',
                onPressed: chat.requestOnlineList,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Obx(() {
            final selectedId = chat.selectedFriend.value;
            final groupSelected = selectedId == groupPeerId;
            final unreadMap = chat.unread.value;

            return ListView(
              children: [
                if (chat.pendingRequests.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      '好友申请（${chat.pendingRequests.length}）',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  ...chat.pendingRequests.map((request) {
                    final id = request['user_id'].toString();
                    final name = (request['nickname'] ?? id).toString();
                    return ListTile(
                      dense: true,
                      title: Text(name),
                      subtitle: Text(id),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '接受',
                            onPressed: () => chat.acceptFriendRequest(id),
                            icon: const Icon(Icons.check_circle_outline),
                          ),
                          IconButton(
                            tooltip: '拒绝',
                            onPressed: () => chat.rejectFriendRequest(id),
                            icon: const Icon(Icons.cancel_outlined),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 1),
                ],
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
                if (chat.onlineUsers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      '暂无其他在线用户\n等其他人登录后即可私聊',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  ...chat.onlineUsers.map((user) {
                    final id = user['user_id'].toString();
                    final name = (user['nickname'] ?? id).toString();
                    final selected = selectedId == id;
                    final count = unreadMap[id] ?? 0;

                    return _chatTargetTile(
                      context: context,
                      selected: selected,
                      title: name,
                      subtitleWidget: const Row(
                        children: [
                          Icon(Icons.circle, size: 8, color: Colors.green),
                          SizedBox(width: 5),
                          Text('在线', style: TextStyle(fontSize: 12)),
                        ],
                      ),
                      leading: CircleAvatar(
                        radius: 18,
                        child: Text(name.isNotEmpty ? name[0] : '?'),
                      ),
                      unreadCount: count,
                      onTap: () => _selectAndClose(() => chat.selectFriend(id)),
                    );
                  }),
              ],
            );
          }),
        ),
      ],
    );
  }

  void _showAddFriendDialog() {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加好友'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '对方用户 ID',
            hintText: '输入对方注册时使用的用户名',
          ),
          onSubmitted: (_) {
            chat.sendFriendRequest(controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.sendFriendRequest(controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('发送申请'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _showCreateGroupDialog() {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('创建私有群组'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(labelText: '群组名称'),
          onSubmitted: (_) {
            chat.createPrivateGroup(controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.createPrivateGroup(controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('创建'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _showGroupMembersDialog(String groupId) {
    chat.requestGroupMembers(groupId);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('群成员与权限'),
        content: SizedBox(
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
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showInviteToGroupDialog(String groupId) {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('邀请群成员'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '用户 ID',
            hintText: '输入对方注册时使用的用户名',
          ),
          onSubmitted: (_) {
            chat.inviteToGroup(groupId, controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.inviteToGroup(groupId, controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('发送邀请'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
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
  }) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: selected ? scheme.primary : Colors.transparent,
                width: 3,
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
                      color: Colors.red,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      unreadCount > 99 ? '99+' : '$unreadCount',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                if (selected)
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
        showDialog(
          context: context,
          builder: (_) => Dialog.fullscreen(
            backgroundColor: Colors.black,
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
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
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
        showDialog(
          context: context,
          builder: (_) => VideoPlayerDialog(url: url, token: token),
        );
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
  String? _error;
  StreamSubscription? _errorSub;

  @override
  void initState() {
    super.initState();
    _errorSub = _player.stream.error.listen((e) {
      if (mounted) setState(() => _error = '播放失败：$e');
    });
    _player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : Video(controller: _controller),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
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
  bool _playing = false;

  Future<void> _stop() async {
    await _player?.stop();
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _stop();
      return;
    }
    if (_current != null && _current != this) {
      await _current!._stop();
    }
    final player = _player ??= Player();
    _sub ??= player.stream.completed.listen((done) {
      if (done && mounted) setState(() => _playing = false);
    });
    _current = this;
    await player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
    if (mounted) setState(() => _playing = true);
  }

  @override
  void dispose() {
    if (_current == this) _current = null;
    _sub?.cancel();
    _player?.dispose();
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
            Icon(
              _playing ? Icons.stop_circle_outlined : Icons.play_circle_outline,
              size: 28,
            ),
            const SizedBox(width: 8),
            Text('${widget.seconds}″'),
          ],
        ),
      ),
    );
  }
}
).hasMatch(name)) {
                      chat.status.value = '用户名需为 3-20 位字母、数字或下划线';
                      return;
                    }
                    if (password.length < 6 || password.length > 64) {
                      chat.status.value = '密码长度需为 6-64 位';
                      return;
                    }
                    if (registerMode) {
                      final nickname = nicknameController.text.trim();
                      chat.register(
                        name,
                        password,
                        nickname.isEmpty ? name : nickname,
                      );
                    } else {
                      chat.login(name, password);
                    }
                  },
                  child: Text(registerMode ? '注册并登录' : '登录'),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => registerMode = !registerMode),
                child: Text(registerMode ? '已有账号？返回登录' : '没有账号？立即注册'),
              ),
              const SizedBox(height: 8),
              Obx(() => Text(chat.status.value)),
              if (!registerMode) ...[
                const SizedBox(height: 12),
                const Text(
                  '演示账号：admin / alice / bob\n密码均为：123456',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
Widget chatView() {
  final isWide = _isWide;

  return Stack(
    children: [
      Column(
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
                      Expanded(
                        child: Column(
                          children: [
                            Expanded(child: messageList()),
                            messageInput(),
                          ],
                        ),
                      ),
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
                : Column(
                    children: [
                      Expanded(child: messageList()),
                      messageInput(),
                    ],
                  ),
          ),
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
      return ListView.builder(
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

          return Align(
            alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              constraints: BoxConstraints(maxWidth: maxBubbleW),
              margin: const EdgeInsets.symmetric(vertical: 5),
              padding: EdgeInsets.all(_isWide ? 11 : 10),
              decoration: BoxDecoration(
                color: mine
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(_isIOS ? 18 : 12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    mine ? '我' : item.from,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const SizedBox(height: 4),
                  MessageContent(item: item, token: chat.token.value),
                ],
              ),
            ),
          );
        },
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

    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(top: BorderSide(color: theme.dividerColor)),
        ),
        padding: EdgeInsets.fromLTRB(isWide ? 12 : 8, 8, isWide ? 12 : 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 上：输入框 / 按住说话
            if (voiceMode)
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
                  voiceMode ? Icons.keyboard_alt_outlined : Icons.mic_none,
                  voiceMode ? '切换为文字输入' : '发送语音',
                  () => setState(() => voiceMode = !voiceMode),
                ),
                if (!voiceMode) ...[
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
    );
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

  Widget friendPanel() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 6, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '好友与在线用户',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              IconButton(
                tooltip: '添加好友',
                onPressed: _showAddFriendDialog,
                icon: const Icon(Icons.person_add_alt_1),
              ),
              IconButton(
                tooltip: '创建私有群组',
                onPressed: _showCreateGroupDialog,
                icon: const Icon(Icons.group_add_outlined),
              ),
              IconButton(
                tooltip: '刷新在线列表',
                onPressed: chat.requestOnlineList,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Obx(() {
            final selectedId = chat.selectedFriend.value;
            final groupSelected = selectedId == groupPeerId;
            final unreadMap = chat.unread.value;

            return ListView(
              children: [
                if (chat.pendingRequests.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      '好友申请（${chat.pendingRequests.length}）',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  ...chat.pendingRequests.map((request) {
                    final id = request['user_id'].toString();
                    final name = (request['nickname'] ?? id).toString();
                    return ListTile(
                      dense: true,
                      title: Text(name),
                      subtitle: Text(id),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '接受',
                            onPressed: () => chat.acceptFriendRequest(id),
                            icon: const Icon(Icons.check_circle_outline),
                          ),
                          IconButton(
                            tooltip: '拒绝',
                            onPressed: () => chat.rejectFriendRequest(id),
                            icon: const Icon(Icons.cancel_outlined),
                          ),
                        ],
                      ),
                    );
                  }),
                  const Divider(height: 1),
                ],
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
                if (chat.onlineUsers.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      '暂无其他在线用户\n等其他人登录后即可私聊',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                else
                  ...chat.onlineUsers.map((user) {
                    final id = user['user_id'].toString();
                    final name = (user['nickname'] ?? id).toString();
                    final selected = selectedId == id;
                    final count = unreadMap[id] ?? 0;

                    return _chatTargetTile(
                      context: context,
                      selected: selected,
                      title: name,
                      subtitleWidget: const Row(
                        children: [
                          Icon(Icons.circle, size: 8, color: Colors.green),
                          SizedBox(width: 5),
                          Text('在线', style: TextStyle(fontSize: 12)),
                        ],
                      ),
                      leading: CircleAvatar(
                        radius: 18,
                        child: Text(name.isNotEmpty ? name[0] : '?'),
                      ),
                      unreadCount: count,
                      onTap: () => _selectAndClose(() => chat.selectFriend(id)),
                    );
                  }),
              ],
            );
          }),
        ),
      ],
    );
  }

  void _showAddFriendDialog() {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('添加好友'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '对方用户 ID',
            hintText: '输入对方注册时使用的用户名',
          ),
          onSubmitted: (_) {
            chat.sendFriendRequest(controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.sendFriendRequest(controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('发送申请'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _showCreateGroupDialog() {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('创建私有群组'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(labelText: '群组名称'),
          onSubmitted: (_) {
            chat.createPrivateGroup(controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.createPrivateGroup(controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('创建'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  void _showGroupMembersDialog(String groupId) {
    chat.requestGroupMembers(groupId);
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('群成员与权限'),
        content: SizedBox(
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
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showInviteToGroupDialog(String groupId) {
    final controller = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('邀请群成员'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '用户 ID',
            hintText: '输入对方注册时使用的用户名',
          ),
          onSubmitted: (_) {
            chat.inviteToGroup(groupId, controller.text);
            Navigator.of(dialogContext).pop();
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              chat.inviteToGroup(groupId, controller.text);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('发送邀请'),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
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
  }) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: selected ? scheme.primary : Colors.transparent,
                width: 3,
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
                      color: Colors.red,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      unreadCount > 99 ? '99+' : '$unreadCount',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                if (selected)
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
        showDialog(
          context: context,
          builder: (_) => Dialog.fullscreen(
            backgroundColor: Colors.black,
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
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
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
        showDialog(
          context: context,
          builder: (_) => VideoPlayerDialog(url: url, token: token),
        );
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
  String? _error;
  StreamSubscription? _errorSub;

  @override
  void initState() {
    super.initState();
    _errorSub = _player.stream.error.listen((e) {
      if (mounted) setState(() => _error = '播放失败：$e');
    });
    _player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
  }

  @override
  void dispose() {
    _errorSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : Video(controller: _controller),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: SafeArea(
              child: IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(context).pop(),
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
  bool _playing = false;

  Future<void> _stop() async {
    await _player?.stop();
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _stop();
      return;
    }
    if (_current != null && _current != this) {
      await _current!._stop();
    }
    final player = _player ??= Player();
    _sub ??= player.stream.completed.listen((done) {
      if (done && mounted) setState(() => _playing = false);
    });
    _current = this;
    await player.open(Media(widget.url, httpHeaders: {'Authorization': 'Bearer ${widget.token}'}));
    if (mounted) setState(() => _playing = true);
  }

  @override
  void dispose() {
    if (_current == this) _current = null;
    _sub?.cancel();
    _player?.dispose();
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
            Icon(
              _playing ? Icons.stop_circle_outlined : Icons.play_circle_outline,
              size: 28,
            ),
            const SizedBox(width: 8),
            Text('${widget.seconds}″'),
          ],
        ),
      ),
    );
  }
}
