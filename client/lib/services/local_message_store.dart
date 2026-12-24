import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/chat_message.dart';

class LocalMessageStore {
  Future<Database>? _opening;
  Future<Database> get _db => _opening ??= _open();

  Future<Database> _open() async {
    if (Platform.isWindows || Platform.isLinux) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    return openDatabase(
      '${await getDatabasesPath()}/groupim_messages.db',
      version: 1,
      onCreate: (db, _) async {
        await db.execute('CREATE TABLE messages(owner TEXT NOT NULL, peer TEXT NOT NULL, message_key TEXT NOT NULL, from_id TEXT NOT NULL, to_id TEXT NOT NULL, body TEXT NOT NULL, ts INTEGER NOT NULL, message_id TEXT, PRIMARY KEY(owner, peer, message_key))');
        await db.execute('CREATE INDEX message_page ON messages(owner, peer, ts DESC)');
      },
    );
  }

  String key(ChatMessage m) => m.messageId?.isNotEmpty == true
      ? 'id:${m.messageId}'
      : 'local:${m.from}|${m.to}|${m.timestamp}|${m.message}';

  Future<void> save(String owner, Iterable<ChatMessage> items) async {
    final db = await _db;
    final batch = db.batch();
    for (final m in items) {
      batch.insert('messages', {'owner': owner, 'peer': m.peerId, 'message_key': key(m),
        'from_id': m.from, 'to_id': m.to, 'body': m.message, 'ts': m.timestamp,
        'message_id': m.messageId}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<ChatMessage>> page(String owner, String peer, {int? before, int limit = 30}) async {
    final rows = await (await _db).query('messages',
      where: before == null ? 'owner = ? AND peer = ?' : 'owner = ? AND peer = ? AND ts < ?',
      whereArgs: before == null ? [owner, peer] : [owner, peer, before],
      orderBy: 'ts DESC, message_key DESC', limit: limit);
    return rows.reversed.map((r) => ChatMessage(from: r['from_id'] as String,
      to: r['to_id'] as String, peerId: r['peer'] as String, message: r['body'] as String,
      timestamp: r['ts'] as int, messageId: r['message_id'] as String?)).toList();
  }

  Future<void> delete(String owner, ChatMessage m) async {
    await (await _db).delete('messages', where: 'owner = ? AND peer = ? AND message_key = ?',
      whereArgs: [owner, m.peerId, key(m)]);
  }
}
