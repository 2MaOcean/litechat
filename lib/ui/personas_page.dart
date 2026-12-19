import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models.dart';
import '../state.dart';
import 'common.dart';

class PersonasPage extends StatelessWidget {
  const PersonasPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ChatController>();
    final personas = controller.data.personas;
    final globalId = controller.data.settings.globalPersonaId;
    return Scaffold(
      appBar: AppBar(title: const Text('人设')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, controller, null),
        icon: const Icon(Icons.add_rounded),
        label: const Text('新建人设'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              '全局人设会用于所有对话；在单个对话的设置里可以临时切换人设（不影响其他对话）。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (personas.isEmpty)
            const SizedBox(
              height: 320,
              child: EmptyState(
                icon: Icons.theater_comedy_outlined,
                title: '还没有人设',
                subtitle: '创建一个人设，例如「简洁的中文助手」「资深翻译」',
              ),
            ),
          for (final p in personas)
            SettingCard(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      p.id == globalId
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: p.id == globalId
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: InkWell(
                        onTap: () async {
                          await controller.setGlobalPersona(
                            p.id == globalId ? null : p.id,
                          );
                          if (context.mounted) {
                            showToast(
                              context,
                              p.id == globalId ? '已取消全局人设' : '已设为全局人设',
                            );
                          }
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.name,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyLarge
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            if (p.systemPrompt.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  p.systemPrompt,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v == 'edit') {
                          await _edit(context, controller, p);
                        } else if (v == 'delete') {
                          final ok = await confirmDialog(
                            context,
                            title: '删除人设',
                            message: '确定删除人设「${p.name}」吗？使用它的对话会回退到全局人设。',
                            confirmText: '删除',
                            destructive: true,
                          );
                          if (ok) await controller.deletePersona(p);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('编辑')),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    ChatController controller,
    Persona? persona,
  ) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonaEditPage(persona: persona),
      ),
    );
  }
}

class PersonaEditPage extends StatefulWidget {
  const PersonaEditPage({super.key, this.persona});
  final Persona? persona;

  @override
  State<PersonaEditPage> createState() => _PersonaEditPageState();
}

class _PersonaEditPageState extends State<PersonaEditPage> {
  late final TextEditingController _name;
  late final TextEditingController _prompt;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.persona?.name ?? '');
    _prompt = TextEditingController(text: widget.persona?.systemPrompt ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.persona == null ? '新建人设' : '编辑人设'),
        actions: [
          TextButton(
            onPressed: () async {
              if (_name.text.trim().isEmpty) {
                showToast(context, '请填写人设名称', error: true);
                return;
              }
              final controller = context.read<ChatController>();
              final p = widget.persona?.clone() ??
                  Persona(id: newId(), name: '', systemPrompt: '');
              p.name = _name.text.trim();
              p.systemPrompt = _prompt.text.trim();
              await controller.savePersona(p);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('保存'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: '名称',
              hintText: '例如：简洁助手',
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _prompt,
            maxLines: 10,
            minLines: 5,
            decoration: const InputDecoration(
              labelText: '人设内容（系统提示词）',
              hintText: '例如：你是一位务实的中文助手，回答简洁清晰，先给结论再展开。',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '你可以描述角色、语气、知识范围和做事方式。它会作为系统提示词注入对话，并与「回答要求」、记忆一起发送给模型。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
