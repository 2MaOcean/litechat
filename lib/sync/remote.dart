/// 同步过程中与远端交互失败的异常（WebDAV / OneDrive 等）。
class RemoteSyncException implements Exception {
  RemoteSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}
