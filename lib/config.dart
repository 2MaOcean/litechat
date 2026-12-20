/// 应用内置的 OAuth 配置。
///
/// 由构建者提前在 Azure 应用注册里创建应用，构建时通过
/// `--dart-define=ONEDRIVE_CLIENT_ID=...` 注入，普通用户不需要自己注册。
/// 客户端的 ID 本身不是机密（公共客户端没有 client secret）。
const String kBuiltInOneDriveClientId = String.fromEnvironment(
  'ONEDRIVE_CLIENT_ID',
);

const String kBuiltInOneDriveTenant = String.fromEnvironment(
  'ONEDRIVE_TENANT',
  defaultValue: 'common',
);

/// 取最终使用的 OneDrive 客户端 ID：用户在该设备填写过的值优先，否则用内置值。
String effectiveOneDriveClientId(String configured) {
  final value = configured.trim();
  if (value.isNotEmpty) return value;
  return kBuiltInOneDriveClientId.trim();
}

String effectiveOneDriveTenant(String configured) {
  final value = configured.trim();
  if (value.isNotEmpty) return value;
  return kBuiltInOneDriveTenant.trim().isEmpty
      ? 'common'
      : kBuiltInOneDriveTenant.trim();
}

bool get hasBuiltInOneDriveApp => kBuiltInOneDriveClientId.trim().isNotEmpty;
