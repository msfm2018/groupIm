import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_message.dart';

/// Per-device conversation metadata.
///
/// Message history remains authoritative on the server. This store keeps the
/// local conversation membership and last-message index so the message list
/// and its ordering survive app restarts and new logins on this device.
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

  Future<List<String>?> loadConversationIds(String owner) async {
    if (owner.isEmpty) return null;
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.getString('groupim.conversation_ids.$owner');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<String>()
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveConversationIds(String owner, Iterable<String> ids) async {
    if (owner.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    final unique = ids.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet();
    await preferences.setString(
      'groupim.conversation_ids.$owner',
      jsonEncode(unique.toList(growable: false)),
    );
  }

  Future<void> removeLastMessage(String owner, String peerId) async {
    if (owner.isEmpty || peerId.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_key(owner, peerId));
  }

  Future<void> removeConversation(String owner, String peerId) async {
    if (owner.isEmpty || peerId.isEmpty) return;
    await removeLastMessage(owner, peerId);
    final ids = await loadConversationIds(owner);
    if (ids != null) {
      ids.remove(peerId);
      await saveConversationIds(owner, ids);
    }
  }

  Future<void> clearUser(String owner) async {
    if (owner.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove('groupim.conversation_ids.$owner');
    final prefix = 'groupim.conversation_last.$owner.';
    for (final key in preferences.getKeys().where((key) => key.startsWith(prefix))) {
      await preferences.remove(key);
    }
  }
}
