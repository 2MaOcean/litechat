import 'dart:convert';

import 'data.dart';
import 'models.dart';

class ToolException implements Exception {
  ToolException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 简单的记忆 + 工作区文件工具。不是完整 Agent：只提供读写文件与记忆的少量工具。
class ToolRegistry {
  ToolRegistry(this.data);

  final AppData data;

  static const int maxFileSize = 200 * 1024;
  static const int maxReadChars = 20000;

  List<Map<String, dynamic>> schemas({required bool memory, required bool files}) {
    final list = <Map<String, dynamic>>[];
    if (memory) {
      list.addAll([
        {
          'type': 'function',
          'function': {
            'name': 'save_memory',
            'description': '保存一条长期记忆（用户偏好、背景、重要事实等），会写入 memory.json。',
            'parameters': {
              'type': 'object',
              'properties': {
                'content': {'type': 'string', 'description': '要记住的内容，简洁明确'},
                'tags': {
                  'type': 'array',
                  'items': {'type': 'string'},
                  'description': '可选标签',
                },
              },
              'required': ['content'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'search_memory',
            'description': '按关键词搜索长期记忆，关键词为空时返回最近的全部记忆。',
            'parameters': {
              'type': 'object',
              'properties': {
                'query': {'type': 'string', 'description': '搜索关键词'},
              },
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'delete_memory',
            'description': '按 id 删除一条长期记忆。',
            'parameters': {
              'type': 'object',
              'properties': {
                'id': {'type': 'string', 'description': '记忆 id，可从列表中看到'},
              },
              'required': ['id'],
            },
          },
        },
      ]);
    }
    if (files) {
      list.addAll([
        {
          'type': 'function',
          'function': {
            'name': 'list_files',
            'description': '列出工作区中的文件路径。',
            'parameters': {'type': 'object', 'properties': {}},
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'read_file',
            'description': '读取工作区中一个文件的内容。',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {'type': 'string', 'description': '文件路径，如 notes/todo.md'},
              },
              'required': ['path'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'write_file',
            'description': '在工作区创建或覆盖一个文本文件。写入后用户可以在工作区页面查看和导出。',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {'type': 'string', 'description': '文件路径，如 notes/todo.md'},
                'content': {'type': 'string', 'description': '完整的文件内容'},
              },
              'required': ['path', 'content'],
            },
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'delete_file',
            'description': '删除工作区中的一个文件。',
            'parameters': {
              'type': 'object',
              'properties': {
                'path': {'type': 'string', 'description': '文件路径'},
              },
              'required': ['path'],
            },
          },
        },
      ]);
    }
    return list;
  }

  /// 执行工具调用，返回给模型的文本结果。返回的 changed 表示数据是否变化，需要持久化。
  Future<ToolOutcome> execute(String name, String argumentsJson) async {
    Map<String, dynamic> args = <String, dynamic>{};
    if (argumentsJson.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(argumentsJson);
        if (decoded is Map) {
          args = decoded.map((k, v) => MapEntry(k.toString(), v));
        }
      } catch (_) {
        throw ToolException('工具参数不是有效的 JSON');
      }
    }
    switch (name) {
      case 'save_memory':
        final content = (args['content'] as String?)?.trim() ?? '';
        if (content.isEmpty) throw ToolException('content 不能为空');
        final tags = (args['tags'] is List)
            ? (args['tags'] as List).whereType<String>().toList()
            : <String>[];
        final existing = data.memories.where(
          (m) => m.content.trim().toLowerCase() == content.toLowerCase(),
        );
        if (existing.isNotEmpty) {
          final m = existing.first;
          m.tags = {...m.tags, ...tags}.toList();
          m.updatedAt = nowMs();
          return ToolOutcome('这条记忆已存在，已更新标签（id: ${m.id}）。', changed: true);
        }
        final item = MemoryItem(id: newId(), content: content, tags: tags);
        data.memories.add(item);
        return ToolOutcome('已保存记忆（id: ${item.id}）。', changed: true);
      case 'search_memory':
        final query = (args['query'] as String?)?.trim().toLowerCase() ?? '';
        var items = [...data.memories];
        if (query.isNotEmpty) {
          items = items
              .where(
                (m) =>
                    m.content.toLowerCase().contains(query) ||
                    m.tags.any((t) => t.toLowerCase().contains(query)),
              )
              .toList();
        }
        items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        items = items.take(50).toList();
        if (items.isEmpty) return ToolOutcome('没有找到相关记忆。');
        final lines = items
            .map((m) => '- id=${m.id} tags=${m.tags.join(',')} updated=${DateTime.fromMillisecondsSinceEpoch(m.updatedAt).toIso8601String()}\n  ${m.content}')
            .join('\n');
        return ToolOutcome('找到 ${items.length} 条记忆：\n$lines');
      case 'delete_memory':
        final id = (args['id'] as String?) ?? '';
        final before = data.memories.length;
        data.memories.removeWhere((m) => m.id == id);
        if (data.memories.length == before) {
          return ToolOutcome('没有找到 id 为 $id 的记忆。');
        }
        data.tombstones.markDeleted('memory', id, nowMs());
        return ToolOutcome('已删除记忆 $id。', changed: true);
      case 'list_files':
        if (data.files.isEmpty) return ToolOutcome('工作区是空的。');
        final lines = data.files
            .map((f) => '- ${f.path}（${f.content.length} 字符）')
            .join('\n');
        return ToolOutcome('工作区文件：\n$lines');
      case 'read_file':
        final path = AppData.normalizePath((args['path'] as String?) ?? '');
        if (path.isEmpty) throw ToolException('path 不能为空');
        final file = data.fileByPath(path);
        if (file == null) throw ToolException('文件不存在：$path');
        final content = file.content.length > maxReadChars
            ? '${file.content.substring(0, maxReadChars)}\n…（内容过长已截断，共 ${file.content.length} 字符）'
            : file.content;
        return ToolOutcome('文件 $path 的内容：\n$content');
      case 'write_file':
        final rawPath = (args['path'] as String?) ?? '';
        final path = AppData.normalizePath(rawPath);
        if (path.isEmpty) throw ToolException('path 不能为空');
        if (path.split('/').any((s) => s == '..')) {
          throw ToolException('非法路径');
        }
        final content = (args['content'] as String?) ?? '';
        if (content.length > maxFileSize) {
          throw ToolException('文件内容过长（上限 $maxFileSize 字符）');
        }
        final existing = data.fileByPath(path);
        if (existing != null) {
          existing.content = content;
          existing.updatedAt = nowMs();
          return ToolOutcome('已更新文件 $path（${content.length} 字符）。', changed: true);
        }
        data.files.add(WorkspaceFile(path: path, content: content));
        return ToolOutcome('已创建文件 $path（${content.length} 字符）。', changed: true);
      case 'delete_file':
        final path = AppData.normalizePath((args['path'] as String?) ?? '');
        final before = data.files.length;
        data.files.removeWhere((f) => f.path == path);
        if (data.files.length == before) {
          return ToolOutcome('文件不存在：$path');
        }
        data.tombstones.markDeleted('files', path, nowMs());
        return ToolOutcome('已删除文件 $path。', changed: true);
      default:
        throw ToolException('未知工具：$name');
    }
  }
}

class ToolOutcome {
  ToolOutcome(this.text, {this.changed = false});
  final String text;
  final bool changed;
}
