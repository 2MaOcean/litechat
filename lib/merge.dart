import 'data.dart';
import 'models.dart';
import 'sync/conflict.dart';

/// 纯函数合并逻辑：本地数据和同步包数据按 updatedAt / tombstones 做最后写入者胜出，
/// 保证多设备同步时不会把已删除的内容“复活”，也不丢另一台设备上的新对话与分支。
class MergeEngine {
  static int _max(int a, int b) => a > b ? a : b;

  /// 合并两个 AppData（[local] 为主，[remote] 为同步包中的内容）。
  /// 返回一个全新的 AppData，不修改入参。
  static AppData merge(
    AppData local,
    AppData remote, {
    Map<String, String> conversationChoices = const <String, String>{},
    List<ConversationConflict> conflicts = const <ConversationConflict>[],
  }) {
    final mergedTombstones = _mergeTombstones(
      local.tombstones,
      remote.tombstones,
    );
    final result = AppData(
      settings: _mergeSettings(
        local.settings,
        remote.settings,
        mergedTombstones,
      ),
      personas: _mergeKeyed(
        local.personas,
        remote.personas,
        local.tombstones.personas,
        remote.tombstones.personas,
        (p) => p.id,
        (p) => p.updatedAt,
        (p) => p.clone(),
        (old, fresh) => old.clone()..id = fresh.id,
      ),
      memories: _mergeKeyed(
        local.memories,
        remote.memories,
        local.tombstones.memory,
        remote.tombstones.memory,
        (m) => m.id,
        (m) => m.updatedAt,
        (m) => m.clone(),
        (old, fresh) => old.clone()..id = fresh.id,
      ),
      files: _mergeKeyed(
        local.files,
        remote.files,
        local.tombstones.files,
        remote.tombstones.files,
        (f) => f.path,
        (f) => f.updatedAt,
        (f) => f.clone(),
        (old, fresh) => old.clone()..path = fresh.path,
      ),
      folders: {...local.folders, ...remote.folders}.toList(),
      conversations: _mergeConversations(
        local,
        remote,
        choices: conversationChoices,
        conflicts: conflicts,
      ),
      tombstones: mergedTombstones,
      deviceId: local.deviceId,
    );
    // 清理删除标记覆盖的数据（包括时间相同的情况：删除优先）
    result.personas.removeWhere(
      (e) => result.tombstones.isDeleted('personas', e.id, e.updatedAt),
    );
    result.memories.removeWhere(
      (e) => result.tombstones.isDeleted('memory', e.id, e.updatedAt),
    );
    result.files.removeWhere(
      (e) => result.tombstones.isDeleted('files', e.path, e.updatedAt),
    );
    result.folders.removeWhere(
      (e) => result.tombstones.isFolderDeleted(e),
    );
    result.conversations.removeWhere(
      (c) => result.tombstones.isDeleted('conversations', c.id, c.updatedAt),
    );
    for (final c in result.conversations) {
      c.messages.removeWhere(
        (m) => result.tombstones.isDeleted('messages', m.id, m.updatedAt),
      );
      for (final m in c.messages) {
        if (m.parentId != null && c.messageById(m.parentId) == null) {
          m.parentId = null;
        }
      }
      c.ensureValidLeaf();
    }
    // 清理指向已删除对象 / 已删除服务商的引用
    if (result.settings.globalPersonaId != null &&
        result.personaById(result.settings.globalPersonaId) == null) {
      result.settings.globalPersonaId = null;
    }
    if (result.settings.activeProviderId != null &&
        result.providerById(result.settings.activeProviderId) == null) {
      result.settings.activeProviderId = result.settings.providers.isEmpty
          ? null
          : result.settings.providers.first.id;
    }
    for (final c in result.conversations) {
      if (c.providerId != null && result.providerById(c.providerId) == null) {
        c.providerId = null;
      }
      if (c.tempPersonaId != null && result.personaById(c.tempPersonaId) == null) {
        c.tempPersonaId = null;
      }
    }
    return result;
  }

  static Tombstones _mergeTombstones(Tombstones a, Tombstones b) {
    final out = a.clone();
    out.merge(b);
    // 保留全部删除标记：宁可同步包稍大，也不让已删除的对话或消息在其他设备上复活。
    return out;
  }

  static List<T> _mergeKeyed<T>(
    List<T> local,
    List<T> remote,
    Map<String, int> localTomb,
    Map<String, int> remoteTomb,
    String Function(T) keyOf,
    int Function(T) updatedOf,
    T Function(T) copyOf,
    T Function(T, T) rebind,
  ) {
    final map = <String, T>{};
    final timeMap = <String, int>{};
    void consider(T item, Map<String, int> tomb) {
      final key = keyOf(item);
      final deletedAt = tomb[key];
      if (deletedAt != null && deletedAt >= updatedOf(item)) return;
      final existing = map[key];
      if (existing == null) {
        map[key] = copyOf(item);
        timeMap[key] = updatedOf(item);
      } else if (updatedOf(item) > (timeMap[key] ?? 0)) {
        map[key] = copyOf(item);
        timeMap[key] = updatedOf(item);
      }
    }

    for (final x in local) {
      consider(x, remoteTomb);
    }
    for (final x in remote) {
      consider(x, localTomb);
    }
    return map.values.toList();
  }

  static Provider _mergeProvider(Provider a, Provider b) {
    final newer = b.updatedAt > a.updatedAt ? b : a;
    final older = b.updatedAt > a.updatedAt ? a : b;
    final out = newer.clone();
    // API Key 未包含在同步包时会为空，保留本地值
    if (out.apiKey.isEmpty) out.apiKey = older.apiKey;
    if (out.models.isEmpty) out.models = List<String>.from(older.models);
    return out;
  }

  static AppSettings _mergeSettings(
    AppSettings a,
    AppSettings b,
    Tombstones tombstones,
  ) {
    final newer = b.updatedAt > a.updatedAt ? b : a;
    final out = newer.clone();
    // providers 单独逐项合并，并应用删除标记
    final providers = <String, Provider>{};
    void consider(Provider p) {
      final deletedAt = tombstones.providers[p.id];
      if (deletedAt != null && deletedAt >= p.updatedAt) return;
      final existing = providers[p.id];
      providers[p.id] = existing == null
          ? p.clone()
          : _mergeProvider(existing, p);
    }

    for (final p in a.providers) {
      consider(p);
    }
    for (final p in b.providers) {
      consider(p);
    }
    out.providers = providers.values.toList();
    // 局域网主机开关和地址是本机状态：不同步到其他设备，否则另一台设备会
    // 在启动时自动开主机。这里只保留本地（a）的值。
    out.lanSyncEnabled = a.lanSyncEnabled;
    out.lanServerUrl = a.lanServerUrl;
    out.lanSyncPort = a.lanSyncPort;
    // 设备相关的连接配置若新版本为空，沿用旧值，避免丢失
    final older = b.updatedAt > a.updatedAt ? a : b;
    if (out.oneDriveClientId.isEmpty) out.oneDriveClientId = older.oneDriveClientId;
    if (out.webDavUrl.isEmpty) out.webDavUrl = older.webDavUrl;
    if (out.webDavUser.isEmpty) out.webDavUser = older.webDavUser;
    if (out.webDavFileName.isEmpty) out.webDavFileName = older.webDavFileName;
    return out;
  }

  static List<Conversation> _mergeConversations(
    AppData local,
    AppData remote, {
    Map<String, String> choices = const <String, String>{},
    List<ConversationConflict> conflicts = const <ConversationConflict>[],
  }) {
    final localById = {for (final c in local.conversations) c.id: c};
    final remoteById = {for (final c in remote.conversations) c.id: c};
    final tombstonesForConvs = <String, int>{}
      ..addAll(local.tombstones.conversations)
      ..addAll(remote.tombstones.conversations);
    final messageTomb = <String, int>{}
      ..addAll(local.tombstones.messages)
      ..addAll(remote.tombstones.messages);
    final ids = <String>{
      ...localById.keys,
      ...remoteById.keys,
    };
    final out = <Conversation>[];
    for (final id in ids) {
      final a = localById[id];
      final b = remoteById[id];
      final deletedAt = tombstonesForConvs[id];
      if (a == null && b == null) continue;
      final newestUpdated = _max(a?.updatedAt ?? 0, b?.updatedAt ?? 0);
      if (deletedAt != null && deletedAt >= newestUpdated) continue;
      if (a == null) {
        out.add(b!.clone());
        continue;
      }
      if (b == null) {
        out.add(a.clone());
        continue;
      }
      // 保留较新的元数据，合并消息树
      final choice = choices[id];
      // 用户作出选择后，把胜出的一方的 updatedAt 提升到现在，这样另一端
      // 同步时只有“远程变新”这一侧改动，不会再次弹出同一个冲突。
      if (choice == 'useLocal') {
        out.add(a.clone()..updatedAt = nowMs());
        continue;
      }
      if (choice == 'useRemote') {
        out.add(b.clone()..updatedAt = nowMs());
        continue;
      }
      if (choice == 'fork') {
        // 本地保留原 id，远程复制为一条新对话，两边都不丢。
        out.add(a.clone()..updatedAt = nowMs());
        final remoteCopy = b.clone()
          ..id = newId()
          ..title = '${b.title}（远程分支）'
          ..updatedAt = nowMs()
          ..createdAt = nowMs();
        out.add(remoteCopy);
        continue;
      }
      final newer = b.updatedAt > a.updatedAt ? b : a;
      final merged = a.clone();
      merged.title = newer.title;
      merged.providerId = newer.providerId ?? merged.providerId;
      merged.model = newer.model ?? merged.model;
      merged.pinned = newer.pinned || merged.pinned;
      merged.useMemory = newer.useMemory;
      merged.useFiles = newer.useFiles;
      merged.useWeb = newer.useWeb;
      merged.tempPersonaEnabled = newer.tempPersonaEnabled;
      merged.tempPersonaId = newer.tempPersonaId;
      merged.tempRequirementEnabled = newer.tempRequirementEnabled;
      merged.tempRequirement = newer.tempRequirement;
      merged.reasoningEffort = newer.reasoningEffort;
      merged.temperature = newer.temperature;
      merged.topP = newer.topP;
      merged.maxTokens = newer.maxTokens;
      merged.contextSummary = newer.contextSummary;
      merged.contextSummaryThrough = newer.contextSummaryThrough;
      merged.currentLeafId = newer.currentLeafId;
      merged.createdAt =
          a.createdAt < b.createdAt ? a.createdAt : b.createdAt;
      merged.updatedAt = newestUpdated;

      final messages = <String, ChatMessage>{};
      final updates = <String, int>{};
      void addMessage(ChatMessage m) {
        final deleted = messageTomb[m.id];
        if (deleted != null && deleted >= m.updatedAt) return;
        final existing = messages[m.id];
        if (existing == null || m.updatedAt > (updates[m.id] ?? 0)) {
          messages[m.id] = m.clone();
          updates[m.id] = m.updatedAt;
        }
      }

      for (final m in a.messages) {
        addMessage(m);
      }
      for (final m in b.messages) {
        addMessage(m);
      }
      merged.messages = messages.values.toList();
      // 固定排序，保证“最近叶子”的选择稳定
      merged.messages.sort((x, y) {
        final c = x.createdAt.compareTo(y.createdAt);
        if (c != 0) return c;
        final p = (x.parentId ?? '').compareTo(y.parentId ?? '');
        if (p != 0) return p;
        return x.id.compareTo(y.id);
      });
      // 修复父节点丢失
      for (final m in merged.messages) {
        if (m.parentId != null && !messages.containsKey(m.parentId)) {
          m.parentId = null;
        }
      }
      // 如果当前叶子失效（对方改了分支或消息被删），选一个有效叶子
      if (merged.currentLeafId == null ||
          !messages.containsKey(merged.currentLeafId)) {
        merged.currentLeafId = newer.updatedAt >= a.updatedAt
            ? (newer.currentLeafId != null &&
                      messages.containsKey(newer.currentLeafId)
                  ? newer.currentLeafId
                  : _latestLeaf(merged))
            : _latestLeaf(merged);
      }
      out.add(merged);
    }
    return out;
  }

  static String? _latestLeaf(Conversation c) {
    if (c.messages.isEmpty) return null;
    final parents = <String>{
      for (final m in c.messages)
        if (m.parentId != null) m.parentId!,
    };
    final leaves = c.messages
        .where((m) => !parents.contains(m.id))
        .toList()
      ..sort((a, b) {
        final t = a.createdAt.compareTo(b.createdAt);
        if (t != 0) return t;
        return a.id.compareTo(b.id);
      });
    return leaves.isEmpty ? c.messages.last.id : leaves.last.id;
  }
}
