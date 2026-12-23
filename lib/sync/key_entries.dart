import '../secrets.dart';

/// key.json 中可跨设备同步的条目（服务商 API Key、AnySearch、生图 Key）。
/// 链接密码、网盘密码、OAuth 令牌只属于本机，不进入同步。
class PortableKeyEntries {
  PortableKeyEntries({
    required this.keys,
    required this.meta,
    required this.removed,
  });

  final Map<String, String> keys;

  /// 每个键最后一次写入时间（毫秒）。
  final Map<String, int> meta;

  /// 每个键最后一次删除时间（毫秒）。
  final Map<String, int> removed;

  factory PortableKeyEntries.empty() =>
      PortableKeyEntries(keys: {}, meta: {}, removed: {});

  Map<String, dynamic> toJson() => {
    'version': 1,
    'keys': keys,
    'meta': meta,
    'removed': removed,
  };

  factory PortableKeyEntries.fromJson(Map<String, dynamic> j) {
    final keys = <String, String>{};
    final meta = <String, int>{};
    final removed = <String, int>{};
    if (j['keys'] is Map) {
      (j['keys'] as Map).forEach((k, v) {
        if (SecretStore.isPortableKey(k.toString()) && v != null) {
          keys[k.toString()] = v.toString();
        }
      });
    }
    if (j['meta'] is Map) {
      (j['meta'] as Map).forEach((k, v) {
        if (v is num) meta[k.toString()] = v.toInt();
      });
    }
    if (j['removed'] is Map) {
      (j['removed'] as Map).forEach((k, v) {
        if (v is num) removed[k.toString()] = v.toInt();
      });
    }
    return PortableKeyEntries(keys: keys, meta: meta, removed: removed);
  }
}

/// 合并两端的 key 条目：按每个键的最后修改 / 删除时间取新者。
PortableKeyEntries mergePortableKeys(
  PortableKeyEntries? local,
  PortableKeyEntries? remote,
) {
  if (local == null) return remote ?? PortableKeyEntries.empty();
  if (remote == null) return local;
  final keys = <String, String>{};
  final meta = <String, int>{};
  final removed = <String, int>{};
  final allKeys = <String>{
    ...local.keys.keys,
    ...local.removed.keys,
    ...remote.keys.keys,
    ...remote.removed.keys,
  };
  for (final key in allKeys) {
    final lSet = local.meta[key] ?? 0;
    final lDel = local.removed[key] ?? 0;
    final rSet = remote.meta[key] ?? 0;
    final rDel = remote.removed[key] ?? 0;
    final best = [lSet, lDel, rSet, rDel].reduce((a, b) => a > b ? a : b);
    if (best == 0) continue;
    if (lSet == best && local.keys.containsKey(key)) {
      keys[key] = local.keys[key]!;
      meta[key] = best;
    } else if (rSet == best && remote.keys.containsKey(key)) {
      keys[key] = remote.keys[key]!;
      meta[key] = best;
    } else if (lDel == best) {
      removed[key] = best;
    } else if (rDel == best) {
      removed[key] = best;
    }
  }
  return PortableKeyEntries(keys: keys, meta: meta, removed: removed);
}
