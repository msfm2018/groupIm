import '../core/app_config.dart';

/// Message types. Media messages are represented by text markers on the wire.
enum MsgKind { text, image, video, file, voice }

const String imgPrefix = '[img]';
const String videoPrefix = '[video]';
const String filePrefix = '[file]';
const String voicePrefix = '[voice]';

String fmtSize(int bytes) {
  if (bytes < 1024) return '${bytes}B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)}KB';
  }
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)}MB';
}

class ChatMessage {
  final String from;
  final String to;
  final String peerId;
  final String message;
  final int timestamp;
  final String? messageId;

  ChatMessage({
    required this.from,
    required this.to,
    required this.peerId,
    required this.message,
    required this.timestamp,
    this.messageId,
  });

  bool isMine(String myId) => from == myId;

  MsgKind get kind {
    if (message.startsWith(imgPrefix)) return MsgKind.image;
    if (message.startsWith(videoPrefix)) return MsgKind.video;
    if (message.startsWith(filePrefix)) return MsgKind.file;
    if (message.startsWith(voicePrefix)) return MsgKind.voice;
    return MsgKind.text;
  }

  String get _prefix {
    switch (kind) {
      case MsgKind.image:
        return imgPrefix;
      case MsgKind.video:
        return videoPrefix;
      case MsgKind.file:
        return filePrefix;
      case MsgKind.voice:
        return voicePrefix;
      case MsgKind.text:
        return '';
    }
  }

  List<String> get _parts =>
      message.substring(_prefix.length).trim().split('|');

  String get mediaUrl {
    final path = _parts.first;
    return path.startsWith('http') ? path : '$httpBase$path';
  }

  int get voiceSeconds =>
      _parts.length > 1 ? int.tryParse(_parts[1]) ?? 0 : 0;

  String get fileName =>
      _parts.length > 2 ? _parts.sublist(1, _parts.length - 1).join('|') : '文件';

  int get fileSize => _parts.length > 2 ? int.tryParse(_parts.last) ?? 0 : 0;
}
