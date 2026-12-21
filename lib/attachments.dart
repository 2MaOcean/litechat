import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import 'models.dart';

class AttachmentException implements Exception {
  AttachmentException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 单个附件的字节上限（base64 后更大；附件会随对话 JSON 同步，不能太大）。
const int maxAttachmentBytes = 6 * 1024 * 1024;

/// 视频不会发给模型（只作为附件保存并在聊天里显示），可以比图片 / 音频更大。
const int maxVideoAttachmentBytes = 24 * 1024 * 1024;

String _mimeForImageName(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.bmp')) return 'image/bmp';
  return 'image/jpeg';
}

String _mimeForAudioName(String name) {
  final lower = name.toLowerCase();
  if (lower.endsWith('.wav')) return 'audio/wav';
  if (lower.endsWith('.mp3')) return 'audio/mpeg';
  if (lower.endsWith('.m4a')) return 'audio/mp4';
  if (lower.endsWith('.ogg')) return 'audio/ogg';
  if (lower.endsWith('.flac')) return 'audio/flac';
  if (lower.endsWith('.webm')) return 'audio/webm';
  return 'audio/wav';
}

MessageAttachment _fromBytes({
  required String kind,
  required String mime,
  required String name,
  required List<int> bytes,
  int? limitBytes,
}) {
  if (bytes.isEmpty) throw AttachmentException('附件是空的：$name');
  final limit = limitBytes ?? maxAttachmentBytes;
  if (bytes.length > limit) {
    throw AttachmentException(
      '附件太大（${(bytes.length / 1024 / 1024).toStringAsFixed(1)} MB），'
      '单个上限 ${limit ~/ 1024 ~/ 1024} MB',
    );
  }
  return MessageAttachment(
    id: newId(),
    kind: kind,
    mime: mime,
    name: name,
    dataBase64: base64Encode(bytes),
    size: bytes.length,
  );
}

class AttachmentPicker {
  AttachmentPicker({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  Future<MessageAttachment?> pickImage() async {
    final file = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 88,
      maxWidth: 2048,
      maxHeight: 2048,
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return _fromBytes(
      kind: 'image',
      mime: file.mimeType ?? _mimeForImageName(file.name),
      name: file.name,
      bytes: bytes,
    );
  }

  Future<MessageAttachment?> pickVideo() async {
    final file = await _picker.pickVideo(source: ImageSource.gallery);
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return _fromBytes(
      kind: 'video',
      mime: file.mimeType ?? 'video/mp4',
      name: file.name,
      bytes: bytes,
      limitBytes: maxVideoAttachmentBytes,
    );
  }

  /// 现场拍照（相机），压缩到 2048 像素以内。
  Future<MessageAttachment?> takePhoto() async {
    final file = await _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 88,
      maxWidth: 2048,
      maxHeight: 2048,
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return _fromBytes(
      kind: 'image',
      mime: file.mimeType ?? _mimeForImageName(file.name),
      name: file.name,
      bytes: bytes,
    );
  }

  /// 现场录制视频（最长 15 秒，需在相机界面确认；上限 24MB）。
  Future<MessageAttachment?> recordVideo() async {
    final file = await _picker.pickVideo(
      source: ImageSource.camera,
      maxDuration: const Duration(seconds: 15),
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return _fromBytes(
      kind: 'video',
      mime: file.mimeType ?? 'video/mp4',
      name: file.name,
      bytes: bytes,
      limitBytes: maxVideoAttachmentBytes,
    );
  }

  /// 上传文本文件：txt / log / md / json / csv 等，以及没有扩展名的文件。
  /// 内容以 UTF-8 解码（非法字节按替换字符处理）；仅支持文本内容。
  Future<MessageAttachment?> pickTextFile() async {
    final file = await FilePicker.pickFile(
      dialogTitle: '选择文本文件（txt / log / 无扩展名等）',
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    final name = file.name.isEmpty ? '文本文件.txt' : file.name;
    final lower = name.toLowerCase();
    final ext = lower.contains('.') ? lower.split('.').last : '';
    const binaryExts = {
      'pdf', 'zip', 'rar', '7z', 'gz', 'tar', 'png', 'jpg', 'jpeg', 'gif',
      'webp', 'bmp', 'heic', 'mp3', 'wav', 'm4a', 'ogg', 'flac', 'aac', 'mp4',
      'mov', 'mkv', 'webm', 'avi', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx',
      'apk', 'exe', 'dll', 'so', 'bin', 'class', 'jar',
    };
    if (binaryExts.contains(ext)) {
      throw AttachmentException('「$name」不是文本文件，无法作为文本上传');
    }
    // 二进制内容（含 NUL 字节）不让用户误当作文本上传。
    if (bytes.take(4096).any((b) => b == 0)) {
      throw AttachmentException('「$name」看起来是二进制文件，无法作为文本上传');
    }
    // 无扩展名或常见文本扩展名都按文本读取；其他扩展名也尝试按文本解码。
    final text = utf8.decode(bytes, allowMalformed: true);
    final mime = switch (ext) {
      'json' => 'application/json',
      'md' || 'markdown' => 'text/markdown',
      'csv' => 'text/csv',
      'xml' => 'application/xml',
      'html' || 'htm' => 'text/html',
      'yaml' || 'yml' => 'text/yaml',
      _ => 'text/plain',
    };
    final bytesOut = utf8.encode(text);
    if (bytesOut.length > maxAttachmentBytes) {
      final mb = (bytesOut.length / 1024 / 1024).toStringAsFixed(1);
      throw AttachmentException(
        '文本文件太大（$mb MB），单个上限 ${maxAttachmentBytes ~/ 1024 ~/ 1024} MB',
      );
    }
    return MessageAttachment(
      id: newId(),
      kind: 'file',
      mime: mime,
      name: name,
      dataBase64: base64Encode(bytesOut),
      size: bytesOut.length,
    );
  }

  /// 音频 / 任意文件统一用文件选择器；音频按扩展名识别。
  Future<MessageAttachment?> pickAudioOrFile() async {
    final file = await FilePicker.pickFile();
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    final lower = file.name.toLowerCase();
    final isAudio = lower.endsWith('.wav') ||
        lower.endsWith('.mp3') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.flac') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.webm');
    return _fromBytes(
      kind: isAudio ? 'audio' : 'file',
      mime: isAudio ? _mimeForAudioName(file.name) : 'application/octet-stream',
      name: file.name,
      bytes: bytes,
    );
  }

  /// 把内存中的录音字节转成附件。
  MessageAttachment fromRecordedAudio({
    required List<int> bytes,
    String mime = 'audio/wav',
    String name = '录音.wav',
  }) => _fromBytes(kind: 'audio', mime: mime, name: name, bytes: bytes);
}
