import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:groupim_client/services/auth_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('login posts credentials and parses the session response', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/login');
      expect(request.headers['content-type'], contains('application/json'));
      expect(jsonDecode(request.body), {
        'username': 'alice',
        'password': 'secret123',
      });
      return http.Response(
        jsonEncode({
          'code': 0,
          'user_id': 'alice',
          'nickname': 'Alice',
          'token': 'session-token',
        }),
        200,
      );
    });
    final service = AuthService(client: client);

    final response = await service.login('alice', 'secret123');

    expect(response.isSuccess, isTrue);
    expect(response.data['token'], 'session-token');
    service.close();
  });

  test('register posts nickname and reports server validation errors', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/register');
      expect(jsonDecode(request.body), {
        'username': 'alice',
        'password': 'secret123',
        'nickname': 'Alice',
      });
      return http.Response(
        jsonEncode({'code': 1, 'msg': '用户名已存在'}),
        409,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = AuthService(client: client);

    final response = await service.register(
      'alice',
      'secret123',
      'Alice',
    );

    expect(response.isSuccess, isFalse);
    expect(response.data['msg'], '用户名已存在');
    service.close();
  });

  test('logout sends the bearer token in an authorization header', () async {
    final client = MockClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.path, '/logout');
      expect(request.headers['authorization'], 'Bearer session-token');
      return http.Response('{}', 200);
    });
    final service = AuthService(client: client);

    await service.logout('session-token');

    service.close();
  });
}
