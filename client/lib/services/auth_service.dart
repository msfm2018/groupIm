import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/app_config.dart';

class AuthResponse {
  const AuthResponse({required this.statusCode, required this.data});

  final int statusCode;
  final Map<String, dynamic> data;

  bool get isSuccess => statusCode >= 200 &&
      statusCode < 300 &&
      data['code'] == 0;
}

class AuthService {
  AuthService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  Future<AuthResponse> login(String username, String password) {
    return _post('/login', {
      'username': username,
      'password': password,
    });
  }

  Future<AuthResponse> register(
    String username,
    String password,
    String nickname,
  ) {
    return _post('/register', {
      'username': username,
      'password': password,
      'nickname': nickname,
    });
  }

  Future<void> logout(String token) async {
    if (token.isEmpty) return;
    await _client.post(
      Uri.parse('$httpBase/logout'),
      headers: {'Authorization': 'Bearer $token'},
    );
  }

  Future<AuthResponse> _post(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await _client.post(
      Uri.parse('$httpBase$path'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final data = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    return AuthResponse(statusCode: response.statusCode, data: data);
  }

  void close() => _client.close();
}
