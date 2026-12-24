import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:groupim_client/models/chat_message.dart';
import 'package:groupim_client/services/conversation_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('last messages persist independently for each account', () async {
    final store = ConversationStore();
    final message = ChatMessage(
      from: 'alice',
      to: 'bob',
      peerId: 'bob',
      message: 'hello',
      timestamp: 123456,
      messageId: 'message-1',
    );

    await store.saveLastMessage('alice', message);

    final alice = await store.loadLastMessages('alice');
    final bob = await store.loadLastMessages('bob');

    expect(alice['bob']?.message, 'hello');
    expect(alice['bob']?.timestamp, 123456);
    expect(alice['bob']?.messageId, 'message-1');
    expect(bob, isEmpty);
  });

  test('removing a local conversation does not affect another account', () async {
    final store = ConversationStore();
    await store.saveLastMessage(
      'alice',
      ChatMessage(
        from: 'alice',
        to: 'bob',
        peerId: 'bob',
        message: 'local message',
        timestamp: 100,
      ),
    );
    await store.saveLastMessage(
      'bob',
      ChatMessage(
        from: 'bob',
        to: 'alice',
        peerId: 'alice',
        message: 'other device account',
        timestamp: 200,
      ),
    );

    await store.removeConversation('alice', 'bob');

    expect(await store.loadLastMessages('alice'), isEmpty);
    expect((await store.loadLastMessages('bob'))['alice']?.message,
        'other device account');
  });

  test('conversation membership distinguishes first launch from an empty list', () async {
    final store = ConversationStore();

    expect(await store.loadConversationIds('alice'), isNull);

    await store.saveConversationIds('alice', ['bob', 'carol', 'bob']);

    expect(await store.loadConversationIds('alice'), ['bob', 'carol']);
  });

  test('removing a conversation removes only this device local membership', () async {
    final store = ConversationStore();
    await store.saveConversationIds('alice', ['bob', 'carol']);
    await store.saveLastMessage(
      'alice',
      ChatMessage(
        from: 'alice',
        to: 'bob',
        peerId: 'bob',
        message: 'hello',
        timestamp: 321,
      ),
    );

    await store.removeConversation('alice', 'bob');

    expect(await store.loadConversationIds('alice'), ['carol']);
    expect(await store.loadLastMessages('alice'), isEmpty);
  });

  test('deleting the last local message keeps the conversation membership', () async {
    final store = ConversationStore();
    await store.saveConversationIds('alice', ['bob']);
    await store.saveLastMessage(
      'alice',
      ChatMessage(
        from: 'alice',
        to: 'bob',
        peerId: 'bob',
        message: 'hello',
        timestamp: 321,
      ),
    );

    await store.removeLastMessage('alice', 'bob');

    expect(await store.loadConversationIds('alice'), ['bob']);
    expect(await store.loadLastMessages('alice'), isEmpty);
  });

  test('corrupt records do not prevent valid conversations from loading', () async {
    SharedPreferences.setMockInitialValues({
      'groupim.conversation_last.alice.bob':
          '{"from":"alice","to":"bob","message":"ok","timestamp":123}',
      'groupim.conversation_last.alice.carol': '{broken json',
    });
    final store = ConversationStore();

    final loaded = await store.loadLastMessages('alice');

    expect(loaded.keys, ['bob']);
    expect(loaded['bob']?.message, 'ok');
  });
}
