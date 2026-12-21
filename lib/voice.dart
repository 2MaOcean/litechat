import 'dart:async';
import 'dart:io';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

/// 全局共享的语音服务（输入、录音与朗读互斥使用）。
final VoiceService sharedVoice = VoiceService();

/// 语音输入（系统语音识别）与朗读（TTS）。
class VoiceService {
  final stt.SpeechToText _speech = stt.SpeechToText();
  FlutterTts? _ttsInstance;
  FlutterTts get _tts => _ttsInstance ??= FlutterTts();
  AudioRecorder? _recorderInstance;
  AudioRecorder get _recorder => _recorderInstance ??= AudioRecorder();

  bool _ttsReady = false;
  String? _recordPath;
  DateTime? _recordStartedAt;

  Future<bool> initSpeech() async {
    try {
      return await _speech.initialize();
    } catch (_) {
      return false;
    }
  }

  bool get isListening => _speech.isListening;
  bool get isRecording => _recordPath != null;

  /// 开始系统语音识别。[onPartial] 收到识别中的文本，结束后 [onDone] 收到最终文本。
  Future<bool> startListening({
    required void Function(String text) onPartial,
    required void Function(String text) onDone,
    void Function(String error)? onError,
    String localeId = 'zh_CN',
  }) async {
    final ok = await initSpeech();
    if (!ok) {
      onError?.call('语音识别不可用：请检查麦克风 / 语音识别权限，或在系统设置中安装语音识别服务');
      return false;
    }
    await _speech.listen(
      onResult: (result) {
        final text = result.recognizedWords;
        if (result.finalResult) {
          onDone(text);
        } else {
          onPartial(text);
        }
      },
      listenOptions: stt.SpeechListenOptions(
        localeId: localeId,
        partialResults: true,
        cancelOnError: true,
        listenMode: stt.ListenMode.dictation,
      ),
    );
    return true;
  }

  Future<void> stopListening() async {
    try {
      await _speech.stop();
    } catch (_) {}
  }

  /// 录音为音频文件（用于多模态附件），默认 16kHz 单声道 WAV。
  Future<void> startRecording() async {
    final dir = await getTemporaryDirectory();
    final path = p.join(
      dir.path,
      'litechat_voice_${DateTime.now().millisecondsSinceEpoch}.wav',
    );
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.wav, numChannels: 1),
      path: path,
    );
    _recordPath = path;
    _recordStartedAt = DateTime.now();
  }

  /// 保存一段录音到工作区使用的长期目录，返回文件路径。
  /// 不传 [sourcePath] 时把当前正在录制的文件移走（用于“保存到工作区”）。
  Future<String?> saveRecordingToDirectory({
    required String directory,
    String? sourcePath,
    String fileName = '',
  }) async {
    final src = sourcePath ?? _recordPath;
    if (src == null || !await File(src).exists()) return null;
    final dir = Directory(directory);
    await dir.create(recursive: true);
    final name = fileName.isEmpty
        ? 'recording-${DateTime.now().millisecondsSinceEpoch}.wav'
        : fileName;
    final target = p.join(dir.path, name);
    await File(src).copy(target);
    return target;
  }

  int get recordSeconds {
    final started = _recordStartedAt;
    if (started == null) return 0;
    return DateTime.now().difference(started).inSeconds;
  }

  /// 停止录音并返回文件路径；取消时返回 null 并删除文件。
  Future<String?> stopRecording({bool discard = false}) async {
    final path = await _recorder.stop();
    final saved = _recordPath;
    _recordPath = null;
    _recordStartedAt = null;
    if (discard) {
      try {
        if (saved != null) await File(saved).delete();
      } catch (_) {}
      return null;
    }
    return path ?? saved;
  }

  Future<bool> hasMicrophone() async {
    try {
      return await _recorder.hasPermission();
    } catch (_) {
      return false;
    }
  }

  Future<void> speak(String text, {String? language, double rate = 0.5}) async {
    if (text.trim().isEmpty) return;
    try {
      if (!_ttsReady) {
        await _tts.awaitSpeakCompletion(true);
        _ttsReady = true;
      }
      await _tts.stop();
      if (language != null && language.isNotEmpty) {
        await _tts.setLanguage(language);
      }
      await _tts.setSpeechRate(rate);
      await _tts.speak(text);
    } catch (_) {}
  }

  Future<void> stopSpeaking() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> dispose() async {
    try {
      await _speech.cancel();
    } catch (_) {}
    try {
      final tts = _ttsInstance;
      if (tts != null) await tts.stop();
    } catch (_) {}
    try {
      await _recorderInstance?.dispose();
    } catch (_) {}
  }
}
