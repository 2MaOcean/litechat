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

/// 公开的 OneDrive CLI 客户端 ID（abraunegg/onedrive 项目默认使用的应用，
/// 已注册 http://localhost/callback 重定向与设备码流，scope 包含
/// Files.ReadWrite.AppFolder）。它不是机密，可以在公共客户端流程中使用；
/// 属于第三方应用，可能随时被其所有者修改或停用。
const String kPublicOneDriveClientId =
    'd50ca740-c83f-4d1b-b616-12c519384f0c';

/// 取最终使用的 OneDrive 客户端 ID：用户在该设备填写过的值优先，
/// 其次构建时注入的值，最后回退到公开的 onedrive CLI 应用。
String effectiveOneDriveClientId(String configured) {
  final value = configured.trim();
  if (value.isNotEmpty) return value;
  final builtIn = kBuiltInOneDriveClientId.trim();
  if (builtIn.isNotEmpty) return builtIn;
  return kPublicOneDriveClientId;
}

String effectiveOneDriveTenant(String configured) {
  final value = configured.trim();
  if (value.isNotEmpty) return value;
  return kBuiltInOneDriveTenant.trim().isEmpty
      ? 'common'
      : kBuiltInOneDriveTenant.trim();
}

bool get hasBuiltInOneDriveApp => true;
