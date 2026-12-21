import 'dart:convert';
import 'dart:typed_data';

import 'models.dart';

class WorkspaceFileException implements Exception {
  WorkspaceFileException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 工作区单个文件上限：10MB（图片、音频、视频、PDF 等二进制文件同样适用）。
/// 小于等于该大小的文件都会包含在 .lcpk 同步包中随其他数据一起同步。
const int maxWorkspaceFileBytes = 10 * 1024 * 1024;

const Set<String> _textExtensions = {
  'txt', 'log', 'md', 'markdown', 'json', 'yaml', 'yml', 'xml', 'csv',
  'ini', 'conf', 'cfg', 'toml', 'dart', 'py', 'js', 'ts', 'java', 'kt',
  'c', 'h', 'cpp', 'go', 'rs', 'sh', 'bat', 'html', 'htm', 'css', 'sql',
  'properties', 'gitignore', 'env', 'srt', 'vtt',
};

const Set<String> _imageExtensions = {
  'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'heic', 'heif',
};

const Set<String> _audioExtensions = {
  'wav', 'mp3', 'm4a', 'ogg', 'oga', 'flac', 'aac', 'opus', 'weba',
};

const Set<String> _videoExtensions = {
  'mp4', 'mov', 'mkv', 'webm', 'avi', '3gp', 'm4v',
};

/// 字幕属于文本，避免 webm 被误判为视频。
String workspaceExtension(String path) {
  final base = path.split('/').last;
  final dot = base.lastIndexOf('.');
  if (dot <= 0) return '';
  return base.substring(dot + 1).toLowerCase();
}

String workspaceMimeForName(String name) {
  final ext = workspaceExtension(name);
  const map = {
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
    'heic': 'image/heic',
    'heif': 'image/heif',
    'wav': 'audio/wav',
    'mp3': 'audio/mpeg',
    'm4a': 'audio/mp4',
    'ogg': 'audio/ogg',
    'oga': 'audio/ogg',
    'flac': 'audio/flac',
    'aac': 'audio/aac',
    'opus': 'audio/opus',
    'mp4': 'video/mp4',
    'mov': 'video/quicktime',
    'mkv': 'video/x-matroska',
    'webm': 'video/webm',
    'avi': 'video/x-msvideo',
    '3gp': 'video/3gpp',
    'm4v': 'video/x-m4v',
    'pdf': 'application/pdf',
    'zip': 'application/zip',
    'json': 'application/json',
    'md': 'text/markdown',
    'markdown': 'text/markdown',
    'csv': 'text/csv',
    'xml': 'application/xml',
    'html': 'text/html',
    'htm': 'text/html',
    'yaml': 'text/yaml',
    'yml': 'text/yaml',
    'log': 'text/plain',
    'txt': 'text/plain',
  };
  if (map.containsKey(ext)) return map[ext]!;
  if (_textExtensions.contains(ext)) return 'text/plain';
  return 'application/octet-stream';
}

bool workspaceLooksLikeText(String name, List<int> bytes) {
  final ext = workspaceExtension(name);
  if (_imageExtensions.contains(ext) ||
      _audioExtensions.contains(ext) ||
      _videoExtensions.contains(ext) ||
      ext == 'pdf' ||
      ext == 'zip' ||
      ext == 'xlsx' ||
      ext == 'docx' ||
      ext == 'pptx') {
    return false;
  }
  if (_textExtensions.contains(ext)) return true;
  final limit = bytes.length < 4096 ? bytes.length : 4096;
  for (var i = 0; i < limit; i++) {
    if (bytes[i] == 0) return false;
  }
  if (ext.isEmpty) return true;
  // 未知扩展名：看是否主要是可打印字符，是则当文本处理。
  var printable = 0;
  for (var i = 0; i < limit; i++) {
    final b = bytes[i];
    if (b == 9 || b == 10 || b == 13 || (b >= 32 && b < 127) || b >= 0x80) {
      printable++;
    }
  }
  return limit == 0 || printable / limit > 0.9;
}

/// 从字节构造工作区文件：文本存入 content，其他存入 base64。
WorkspaceFile workspaceFileFromBytes({
  required String path,
  required List<int> bytes,
  String? mime,
  String? originalName,
}) {
  final name = originalName ?? path;
  if (bytes.length > maxWorkspaceFileBytes) {
    final mb = (bytes.length / 1024 / 1024).toStringAsFixed(1);
    throw WorkspaceFileException(
      '文件太大（$mb MB），工作区单个文件上限 '
      '${maxWorkspaceFileBytes ~/ 1024 ~/ 1024} MB',
    );
  }
  final type = mime ?? workspaceMimeForName(name);
  if (workspaceLooksLikeText(name, bytes)) {
    final text = utf8.decode(bytes, allowMalformed: true);
    if (utf8.encode(text).length > maxWorkspaceFileBytes) {
      throw WorkspaceFileException('文本文件过大（上限 10 MB）');
    }
    return WorkspaceFile(path: path, content: text, mime: type);
  }
  return WorkspaceFile(
    path: path,
    dataBase64: base64Encode(bytes),
    mime: type,
  );
}

/// 把工作区文件转成可以发到对话里的附件（用于“发送到对话”）。
MessageAttachment? workspaceFileAsAttachment(WorkspaceFile file) {
  final bytes = file.isBinary
      ? base64Decode(file.dataBase64)
      : Uint8List.fromList(utf8.encode(file.content));
  final kind = file.isImage
      ? 'image'
      : file.isAudio
      ? 'audio'
      : file.isVideo
      ? 'video'
      : 'file';
  return MessageAttachment(
    id: newId(),
    kind: kind,
    mime: file.mime.isEmpty ? workspaceMimeForName(file.path) : file.mime,
    name: file.path.split('/').last,
    dataBase64: base64Encode(bytes),
    size: bytes.length,
  );
}
