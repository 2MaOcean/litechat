import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../sync_pack.dart';

/// 单个同步文件的加密 / 解密。
///
/// 采用与旧 .lcpk 相同的密码 + PBKDF2 派生密钥，AES-256-GCM 认证加密，
/// 但每个文件独立加盐、独立随机 nonce，因此：
/// - 修改一个对话只会上传该对话对应的一个文件；
/// - 两个文件相同的明文不会产生相同的密文（不会泄露内容是否相同）；
/// - 文件头带明文魔数与版本，便于识别与升级。
///
/// 格式：
///   [0..3]  "LCF1"   魔数
///   [4..19] 盐（16 字节）
///   [20..31] nonce（12 字节）
///   [32..]  密文 + 16 字节 MAC
class EncryptedFile {
  static const List<int> magic = [0x4c, 0x43, 0x46, 0x31]; // LCF1
  static const int kdfIterations = 100000;
  static const int _saltLen = 16;
  static const int _nonceLen = 12;

  static Future<Uint8List> encrypt(
    Uint8List plain,
    String password, {
    List<int>? aad,
  }) async {
    if (password.isEmpty) throw SyncPackException('密码不能为空');
    final salt = _randomBytes(_saltLen);
    final nonce = _randomBytes(_nonceLen);
    final key = await deriveKey(password, salt);
    final aes = AesGcm.with256bits();
    final header = <int>[...magic, ...salt, ...nonce];
    final box = await aes.encrypt(
      plain,
      secretKey: key,
      nonce: nonce,
      aad: [...header, ...?aad],
    );
    final out = BytesBuilder(copy: false)
      ..add(header)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return out.toBytes();
  }

  static Future<Uint8List> decrypt(
    Uint8List bytes,
    String password, {
    List<int>? aad,
  }) async {
    if (password.isEmpty) throw SyncPackException('请输入同步密码');
    if (!looksLikeEncryptedFile(bytes)) {
      throw SyncPackException('不是有效的 LiteChat 加密文件');
    }
    final header = bytes.sublist(0, 4 + _saltLen + _nonceLen);
    final salt = bytes.sublist(4, 4 + _saltLen);
    final nonce = bytes.sublist(4 + _saltLen, 4 + _saltLen + _nonceLen);
    final body = bytes.sublist(4 + _saltLen + _nonceLen);
    if (body.length < 16) {
      throw SyncPackException('加密文件已损坏');
    }
    final cipher = body.sublist(0, body.length - 16);
    final mac = body.sublist(body.length - 16);
    final key = await deriveKey(password, salt);
    final aes = AesGcm.with256bits();
    try {
      final clear = await aes.decrypt(
        SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: [...header, ...?aad],
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw SyncPackException('同步密码错误或文件已损坏');
    } catch (_) {
      throw SyncPackException('同步密码错误或文件已损坏');
    }
  }

  static bool looksLikeEncryptedFile(List<int> bytes) {
    if (bytes.length <= 4 + _saltLen + _nonceLen + 16) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[i] != magic[i]) return false;
    }
    return true;
  }

  static Future<SecretKey> deriveKey(String password, List<int> salt) async {
    final pbkdf2 = Pbkdf2.hmacSha256(
      iterations: kdfIterations,
      bits: 256,
    );
    return pbkdf2.deriveKeyFromPassword(password: password, nonce: salt);
  }

  static List<int> _randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }
}

/// 将数据拆分成一个个「文件」用于同步（类似 git 的对象 / 文件树）：
/// 每个对话、工作区文件单独存一个文件，修改时只上传变化的文件。
class SyncManifestFile {
  SyncManifestFile({
    required this.path,
    required this.sha256,
    required this.size,
    required this.updatedAt,
    this.deleted = false,
  });

  SyncManifestFile.fromJson(Map<String, dynamic> j)
    : path = j['path']?.toString() ?? '',
      sha256 = j['sha256']?.toString() ?? '',
      size = (j['size'] as num?)?.toInt() ?? 0,
      updatedAt = (j['updatedAt'] as num?)?.toInt() ?? 0,
      deleted = j['deleted'] == true;

  final String path;
  final String sha256;
  final int size;
  final int updatedAt;
  final bool deleted;

  Map<String, dynamic> toJson() => {
    'path': path,
    'sha256': sha256,
    'size': size,
    'updatedAt': updatedAt,
    if (deleted) 'deleted': true,
  };
}

/// 版本库清单：记录当前版本包含的所有文件及内容哈希、以及最近一次提交信息。
class SyncManifest {
  SyncManifest({
    this.version = 1,
    this.parent = '',
    this.generatedAt = 0,
    this.deviceId = '',
    required this.files,
  });

  final int version;

  /// 上一次提交的 manifest 哈希（用于类似 git 的版本链 / 冲突判断）。
  final String parent;

  final int generatedAt;
  final String deviceId;

  /// 文件路径 → 文件信息（文件路径包括 conversations/<id>.json 等）。
  final Map<String, SyncManifestFile> files;

  SyncManifest copy() => SyncManifest(
    version: version,
    parent: parent,
    generatedAt: generatedAt,
    deviceId: deviceId,
    files: {...files},
  );

  factory SyncManifest.fromJson(Map<String, dynamic> j) {
    final files = <String, SyncManifestFile>{};
    final list = j['files'];
    if (list is List) {
      for (final item in list) {
        if (item is Map) {
          final f = SyncManifestFile.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (f.path.isNotEmpty) files[f.path] = f;
        }
      }
    }
    return SyncManifest(
      version: (j['version'] as num?)?.toInt() ?? 1,
      parent: j['parent']?.toString() ?? '',
      generatedAt: (j['generatedAt'] as num?)?.toInt() ?? 0,
      deviceId: j['deviceId']?.toString() ?? '',
      files: files,
    );
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'parent': parent,
    'generatedAt': generatedAt,
    'deviceId': deviceId,
    'files': files.values.map((f) => f.toJson()).toList(),
  };

  String encode() => jsonEncode(toJson());

  static SyncManifest decode(String text) {
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw SyncPackException('manifest 格式错误');
    }
    return SyncManifest.fromJson(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
  }
}

/// 为内容生成与密码绑定的对象名（HMAC-SHA256），类似 git 的 blob 名，
/// 但服务器在不知道同步密码时无法离线猜测内容。
class ObjectNamer {
  ObjectNamer._(this._key);

  final SecretKey _key;

  static Future<ObjectNamer> create(String password) async {
    final pbkdf2 = Pbkdf2.hmacSha256(iterations: 100000, bits: 256);
    final key = await pbkdf2.deriveKeyFromPassword(
      password: password,
      nonce: utf8.encode('LiteChat/object-names/v1'),
    );
    return ObjectNamer._(key);
  }

  Future<String> oidFor(List<int> bytes) async {
    final hmac = Hmac.sha256();
    final mac = await hmac.calculateMac(bytes, secretKey: _key);
    final buffer = StringBuffer();
    for (final b in mac.bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
