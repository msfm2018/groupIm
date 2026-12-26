import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';

import '../controllers/chat_controller.dart';
import '../core/app_config.dart';

class MobileContactProfileArgs {
  const MobileContactProfileArgs({
    required this.chat,
    required this.friendId,
    required this.onMessage,
  });

  final ChatController chat;
  final String friendId;
  final VoidCallback onMessage;
}

class MobileContactProfilePage extends StatelessWidget {
  const MobileContactProfilePage({super.key});

  @override
  Widget build(BuildContext context) {
    final args = rxr.args<MobileContactProfileArgs>();
    if (args == null) {
      return const Scaffold(
        body: Center(child: Text('好友资料页面缺少路由参数')),
      );
    }
    final chat = args.chat;
    final id = args.friendId;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(title: const Text('好友信息')),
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
        final avatarUrl = friend['avatar_url']?.toString().trim() ?? '';
        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 36,
                    backgroundColor: const Color(0xFFE8E8E8),
                    backgroundImage: avatarUrl.isEmpty
                        ? null
                        : NetworkImage(Uri.parse(httpBase).resolve(avatarUrl).toString()),
                    child: avatarUrl.isNotEmpty
                        ? null
                        : Text(
                            name.isEmpty ? '?' : String.fromCharCode(name.runes.first),
                            style: const TextStyle(color: Color(0xFF333333), fontSize: 28),
                          ),
                  ),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 8),
                        Text('GroupIM ID：$id', style: const TextStyle(fontSize: 14, color: Color(0xFF777777))),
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
              _infoRow('昵称', name),
              _infoRow('GroupIM ID', id),
              _infoRow('状态', online ? '在线' : '离线'),
              for (final entry in const {'gender': '性别', 'region': '地区', 'signature': '个性签名'}.entries)
                if ((friend[entry.key] ?? '').toString().isNotEmpty)
                  _infoRow(entry.value, friend[entry.key].toString()),
              const SizedBox(height: 32),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF07C160),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: () {
                  rxr.back<void>();
                  args.onMessage();
                },
                icon: const Icon(Icons.chat_bubble_outline),
                label: const Text('发信息'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: online ? () {
                  rxr.back<void>();
                  chat.startCall(id);
                } : null,
                icon: const Icon(Icons.call_outlined),
                label: const Text('语音通话'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: online ? () {
                  rxr.back<void>();
                  chat.startCall(id, video: true);
                } : null,
                icon: const Icon(Icons.videocam_outlined),
                label: const Text('视频通话'),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(label, style: const TextStyle(fontSize: 14, color: Color(0xFF888888))),
          ),
          Expanded(
            child: Text(value, style: const TextStyle(fontSize: 14, color: Color(0xFF333333))),
          ),
        ],
      ),
    );
  }
}
