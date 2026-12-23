import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_message.dart';

/// Per-device conversation metadata.
///
/// Message history remains authoritative on the server. This store only keeps
/// the last-message index needed to restore the local conversation list and
/// its ordering after an app restart or a new login.
class ConversationStore {
  String _key(String owner, String peerId) =>
      'groupim.conversation_last.$owner.$peerId';

  Future<Map<String, ChatMessage>> loadLastMessages(String owner) async {
    if (owner.isEmpty) return const {};
    final preferences = await SharedPreferences.getInstance();
    final prefix = 'groupim.conversation_last.$owner.';
    final result = <String, ChatMessage>{};

    for (final key in preferences.getKeys()) {
      if (!key.startsWith(prefix)) continue;
      final peerId = key.substring(prefix.length);
      if (peerId.isEmpty) continue;
      final raw = preferences.getString(key);
      if (raw == null || raw.isEmpty) continue;
      try {
        final data = jsonDecode(raw);
        if (data is! Map) continue;
        final from = data['from']?.toString() ?? '';
        final to = data['to']?.toString() ?? '';
        final message = data['message']?.toString() ?? '';
        final timestamp = data['timestamp'];
        if (from.isEmpty || to.isEmpty || timestamp is! int) continue;
        result[peerId] = ChatMessage(
          from: from,
          to: to,
          peerId: peerId,
          message: message,
          timestamp: timestamp,
          messageId: data['message_id']?.toString(),
        );
      } catch (_) {
        // Ignore an invalid record without preventing other conversations
        // from being restored.
      }
    }
    return result;
  }

  Future<void> saveLastMessage(String owner, ChatMessage message) async {
    if (owner.isEmpty || message.peerId.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _key(owner, message.peerId),
      jsonEncode({
        'from': message.from,
        'to': message.to,
        'message': message.message,
        'timestamp': message.timestamp,
        'message_id': message.messageId,
      }),
    );
  }

  Future<void> removeConversation(String owner, String peerId) async {
    if (owner.isEmpty || peerId.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_key(owner, peerId));
  }

  Future<void> clearUser(String owner) async {
    if (owner.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    final prefix = 'groupim.conversation_last.$owner.';
    for (final key in preferences.getKeys().where((key) => key.startsWith(prefix))) {
      await preferences.remove(key);
    }
  }
}
