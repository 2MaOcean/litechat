import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'remote.dart';

class DeviceCodeInfo {
  DeviceCodeInfo({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
    this.message = '',
  });

  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;
  final String message;
}

class OneDriveTokens {
  OneDriveTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresAt;

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt,
  };

  factory OneDriveTokens.fromJson(Map<String, dynamic> j) => OneDriveTokens(
    accessToken: j['accessToken'] as String? ?? '',
    refreshToken: j['refreshToken'] as String? ?? '',
    expiresAt: j['expiresAt'] as int? ?? 0,
  );
}

/// OneDrive 设备码登录（用户在浏览器/手机输入 code 并登录，无需回调地址）。
/// 需要在 Azure 应用注册中允许公共客户端流（设备码流）。
class OneDriveAuth {
  OneDriveAuth({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static final RegExp _tenantPattern = RegExp(r'^[A-Za-z0-9.\-]+$');

  static String normalizeTenant(String tenant) {
    final t = tenant.trim();
    if (t.isEmpty) return 'common';
    if (!_tenantPattern.hasMatch(t)) {
      throw RemoteSyncException('租户 ID 格式不正确');
    }
    return t;
  }

  Uri _tokenUri(String tenant) => Uri.parse(
    'https://login.microsoftonline.com/${normalizeTenant(tenant)}/oauth2/v2.0/token',
  );

  Uri _deviceCodeUri(String tenant) => Uri.parse(
    'https://login.microsoftonline.com/${normalizeTenant(tenant)}/oauth2/v2.0/devicecode',
  );

  String get scope => 'Files.ReadWrite.AppFolder offline_access';

  Future<DeviceCodeInfo> startDeviceCode({
    required String clientId,
    required String tenant,
  }) async {
    if (clientId.trim().isEmpty) {
      throw RemoteSyncException(
        '请先填写 Azure 应用（客户端）ID。可在 Azure 门户注册应用，启用“允许公共客户端流”。',
      );
    }
    final res = await _client.post(
      _deviceCodeUri(tenant),
      body: {'client_id': clientId.trim(), 'scope': scope},
    );
    final json = _decode(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw RemoteSyncException(
        '获取设备码失败：${json['error_description'] ?? json['error'] ?? res.statusCode}',
      );
    }
    return DeviceCodeInfo(
      deviceCode: json['device_code'] as String,
      userCode: json['user_code'] as String,
      verificationUri: json['verification_uri'] as String? ?? 'https://microsoft.com/devicelogin',
      expiresIn: json['expires_in'] is int ? json['expires_in'] as int : 900,
      interval: json['interval'] is int ? json['interval'] as int : 5,
      message: json['message'] as String? ?? '',
    );
  }

  /// 等待用户完成登录。返回 tokens；用户取消时抛出 OneDriveCancelled。
  Future<OneDriveTokens> pollDeviceCode({
    required String clientId,
    required String tenant,
    required DeviceCodeInfo info,
    required Future<bool> Function() isCancelled,
  }) async {
    final deadline = DateTime.now().add(Duration(seconds: info.expiresIn));
    var interval = info.interval < 1 ? 5 : info.interval;
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(Duration(seconds: interval));
      if (await isCancelled()) throw OneDriveCancelled();
      final res = await _client.post(
        _tokenUri(tenant),
        body: {
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          'client_id': clientId.trim(),
          'device_code': info.deviceCode,
        },
      );
      final json = _decode(res);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return _tokensFrom(json);
      }
      final error = json['error'];
      if (error == 'authorization_pending') continue;
      if (error == 'slow_down') {
        interval += 5;
        continue;
      }
      if (error == 'expired_token') {
        throw RemoteSyncException('登录码已过期，请重新获取');
      }
      if (error == 'authorization_declined') {
        throw RemoteSyncException('登录被拒绝');
      }
      throw RemoteSyncException(
        '登录失败：${json['error_description'] ?? error ?? res.statusCode}',
      );
    }
    throw RemoteSyncException('登录码已过期，请重新获取');
  }

  Future<OneDriveTokens> refresh({
    required String clientId,
    required String tenant,
    required String refreshToken,
  }) async {
    final res = await _client.post(
      _tokenUri(tenant),
      body: {
        'grant_type': 'refresh_token',
        'client_id': clientId.trim(),
        'refresh_token': refreshToken,
        'scope': scope,
      },
    );
    final json = _decode(res);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return _tokensFrom(json, fallbackRefresh: refreshToken);
    }
    throw RemoteSyncException(
      'OneDrive 刷新登录失败，请重新登录：${json['error_description'] ?? json['error'] ?? res.statusCode}',
    );
  }

  OneDriveTokens _tokensFrom(Map<String, dynamic> json, {String? fallbackRefresh}) {
    final access = json['access_token'] as String?;
    if (access == null || access.isEmpty) {
      throw RemoteSyncException('登录响应缺少 access_token');
    }
    final expiresIn = json['expires_in'] is int ? json['expires_in'] as int : 3600;
    return OneDriveTokens(
      accessToken: access,
      refreshToken: json['refresh_token'] as String? ?? fallbackRefresh ?? '',
      expiresAt: DateTime.now().millisecondsSinceEpoch + expiresIn * 1000,
    );
  }

  Map<String, dynamic> _decode(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {}
    return <String, dynamic>{};
  }
}

class OneDriveCancelled implements Exception {
  @override
  String toString() => '已取消登录';
}
