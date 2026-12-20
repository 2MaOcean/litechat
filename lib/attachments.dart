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
}) {
  if (bytes.isEmpty) throw AttachmentException('附件是空的：$name');
  if (bytes.length > maxAttachmentBytes) {
    throw AttachmentException(
      '附件太大（${(bytes.length / 1024 / 1024).toStringAsFixed(1)} MB），'
      '单个上限 ${maxAttachmentBytes ~/ 1024 ~/ 1024} MB',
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
