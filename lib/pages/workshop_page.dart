import 'editor_dialog.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../store.dart';

/// Pocket Workshop creates declarative, local-only micro-apps. No source code,
/// network request, phone control, filesystem API or cross-app state is exposed.
class PocketWorkshopPage extends StatefulWidget {
  final AppStore store;

  const PocketWorkshopPage({super.key, required this.store});

  @override
  State<PocketWorkshopPage> createState() => _PocketWorkshopPageState();
}

class _PocketWorkshopPageState extends State<PocketWorkshopPage> {
  Future<void> _create() async {
    final nameController = TextEditingController();
    final descriptionController = TextEditingController();
    final ok = await showEditorDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('创建本地微应用'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              maxLength: 60,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            TextField(
              controller: descriptionController,
              maxLength: 240,
              decoration: const InputDecoration(labelText: '用途说明（可选）'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('创建')),
        ],
      ),
    );
    if (ok != true || !mounted) {
      nameController.dispose();
      descriptionController.dispose();
      return;
    }
    final app = widget.store.createPocketApp(
      nameController.text,
      description: descriptionController.text,
    );
    nameController.dispose();
    descriptionController.dispose();
    if (app == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('最多保存 24 个微应用。')),
      );
      return;
    }
    await _open(app.id);
  }

  Future<void> _open(String id) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PocketAppPreviewPage(store: widget.store, appId: id),
    ));
  }

  Future<void> _editDetails(PocketAppDefinition app) async {
    final nameController = TextEditingController(text: app.name);
    final descriptionController = TextEditingController(text: app.description);
    final ok = await showEditorDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('微应用信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              maxLength: 60,
              decoration: const InputDecoration(labelText: '名称'),
            ),
            TextField(
              controller: descriptionController,
              maxLength: 240,
              decoration: const InputDecoration(labelText: '用途说明'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      widget.store.renamePocketApp(
        app.id,
        nameController.text,
        descriptionController.text,
      );
    }
    nameController.dispose();
    descriptionController.dispose();
  }

  Future<void> _delete(PocketAppDefinition app) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('删除“${app.name}”？'),
        content: const Text('该微应用定义和它自己的本地状态都会删除。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) widget.store.removePocketApp(app.id);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.store,
        builder: (context, _) {
          final apps = widget.store.pocketApps;
          return Scaffold(
            appBar: AppBar(
              title: const Text('Pocket 微应用工坊'),
              actions: [
                IconButton(
                  tooltip: '创建微应用',
                  onPressed: _create,
                  icon: const Icon(Icons.add_box_outlined),
                ),
              ],
            ),
            body: Column(
              children: [
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Text(
                    '微应用使用固定组件白名单和本地独立状态。它们不能执行脚本、访问网络、操控手机或读取其他微应用的数据。',
                    style: TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                ),
                Expanded(
                  child: apps.isEmpty
                      ? const Center(
                          child: Text('还没有微应用。\n点击右上角创建一个本地小工具。',
                              textAlign: TextAlign.center),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                          itemCount: apps.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final app = apps[index];
                            return Card(
                              elevation: 0,
                              margin: EdgeInsets.zero,
                              child: ListTile(
                                leading: const CircleAvatar(
                                  child: Icon(Icons.widgets_outlined),
                                ),
                                title: Text(app.name),
                                subtitle: Text(
                                  '${app.description.isEmpty ? '本地隔离微应用' : app.description}\n${app.components.length} 个白名单组件',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                isThreeLine: true,
                                onTap: () => _open(app.id),
                                trailing: PopupMenuButton<String>(
                                  onSelected: (value) {
                                    if (value == 'edit') {
                                      _editDetails(app);
                                    } else if (value == 'delete') {
                                      _delete(app);
                                    }
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                        value: 'edit', child: Text('编辑名称')),
                                    PopupMenuItem(
                                        value: 'delete', child: Text('删除')),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      );
}

class PocketAppPreviewPage extends StatelessWidget {
  final AppStore store;
  final String appId;

  const PocketAppPreviewPage({
    super.key,
    required this.store,
    required this.appId,
  });

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: store,
        builder: (context, _) {
          final app = store.pocketAppById(appId);
          if (app == null) {
            return const Scaffold(body: Center(child: Text('微应用已删除。')));
          }
          return Scaffold(
            appBar: AppBar(
              title: Text(app.name),
              actions: [
                IconButton(
                  tooltip: '编辑白名单组件',
                  icon: const Icon(Icons.tune_rounded),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PocketAppEditorPage(
                      store: store,
                      appId: app.id,
                    ),
                  )),
                ),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              children: [
                if (app.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(app.description,
                        style: Theme.of(context).textTheme.bodyMedium),
                  ),
                for (final component in app.components)
                  _buildComponent(context, app, component),
                const SizedBox(height: 18),
                const Text(
                  '本页只在当前微应用自己的状态空间内读写数据。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          );
        },
      );

  Widget _buildComponent(
    BuildContext context,
    PocketAppDefinition app,
    PocketAppComponent component,
  ) {
    switch (component.type) {
      case 'text':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(component.text,
              style: Theme.of(context).textTheme.bodyLarge),
        );
      case 'divider':
        return const Divider(height: 28);
      case 'input':
        return _PocketAppInput(
          key: ValueKey('${app.id}:${component.id}'),
          store: store,
          appId: app.id,
          component: component,
          value: (app.state[component.id] ?? '').toString(),
        );
      case 'counter':
        return Card(
          elevation: 0,
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: ListTile(
            title: Text(component.label.isEmpty ? '计数' : component.label),
            trailing: Text(
              '${(app.state[component.id] as num?)?.toInt() ?? 0}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        );
      case 'button':
        final count = (app.state[component.id] as num?)?.toInt() ?? 0;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: FilledButton.tonalIcon(
            onPressed: () => store.setPocketAppData(
              app.id,
              component.id,
              count + 1,
            ),
            icon: const Icon(Icons.add_rounded),
            label: Text(
                '${component.label.isEmpty ? '增加计数' : component.label} ($count)'),
          ),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}

class PocketAppEditorPage extends StatefulWidget {
  final AppStore store;
  final String appId;

  const PocketAppEditorPage({
    super.key,
    required this.store,
    required this.appId,
  });

  @override
  State<PocketAppEditorPage> createState() => _PocketAppEditorPageState();
}

class _PocketAppEditorPageState extends State<PocketAppEditorPage> {
  Future<void> _edit(
      PocketAppDefinition app, PocketAppComponent component) async {
    final labelController = TextEditingController(text: component.label);
    final textController = TextEditingController(text: component.text);
    final ok = await showEditorDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('编辑组件'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (component.type != 'divider')
              TextField(
                controller: labelController,
                autofocus: true,
                maxLength: 60,
                decoration: const InputDecoration(labelText: '标题'),
              ),
            if (component.type == 'text')
              TextField(
                controller: textController,
                maxLines: 4,
                maxLength: 1000,
                decoration: const InputDecoration(labelText: '显示文字'),
              ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(c).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(c).pop(true),
              child: const Text('保存')),
        ],
      ),
    );
    if (ok == true) {
      widget.store.updatePocketComponent(
        app.id,
        component.id,
        label: labelController.text,
        text: textController.text,
      );
    }
    labelController.dispose();
    textController.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: widget.store,
        builder: (context, _) {
          final app = widget.store.pocketAppById(widget.appId);
          if (app == null) {
            return const Scaffold(body: Center(child: Text('微应用已删除。')));
          }
          return Scaffold(
            appBar: AppBar(
              title: const Text('组件白名单'),
              actions: [
                PopupMenuButton<String>(
                  tooltip: '添加白名单组件',
                  icon: const Icon(Icons.add),
                  onSelected: (type) {
                    if (!widget.store.addPocketComponent(app.id, type)) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('组件未添加：最多 40 个或类型不在白名单中。')),
                      );
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'text', child: Text('说明文字')),
                    PopupMenuItem(value: 'input', child: Text('本地输入框')),
                    PopupMenuItem(value: 'counter', child: Text('本地计数显示')),
                    PopupMenuItem(value: 'button', child: Text('本地计数按钮')),
                    PopupMenuItem(value: 'divider', child: Text('分隔线')),
                  ],
                ),
              ],
            ),
            body: ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              itemCount: app.components.length,
              separatorBuilder: (_, __) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final component = app.components[index];
                final typeName = switch (component.type) {
                  'text' => '说明文字',
                  'input' => '本地输入框',
                  'counter' => '本地计数显示',
                  'button' => '本地计数按钮',
                  'divider' => '分隔线',
                  _ => '未支持组件',
                };
                return Card(
                  elevation: 0,
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    leading: const Icon(Icons.drag_indicator_rounded),
                    title: Text(
                        component.label.isEmpty ? typeName : component.label),
                    subtitle: Text(typeName),
                    onTap: () => _edit(app, component),
                    trailing: PopupMenuButton<String>(
                      onSelected: (action) {
                        if (action == 'up') {
                          widget.store
                              .movePocketComponent(app.id, component.id, -1);
                        } else if (action == 'down') {
                          widget.store
                              .movePocketComponent(app.id, component.id, 1);
                        } else if (action == 'delete') {
                          widget.store
                              .removePocketComponent(app.id, component.id);
                        } else if (action == 'edit') {
                          _edit(app, component);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('编辑')),
                        PopupMenuItem(value: 'up', child: Text('上移')),
                        PopupMenuItem(value: 'down', child: Text('下移')),
                        PopupMenuDivider(),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      );
}

class _PocketAppInput extends StatefulWidget {
  final AppStore store;
  final String appId;
  final PocketAppComponent component;
  final String value;

  const _PocketAppInput({
    super.key,
    required this.store,
    required this.appId,
    required this.component,
    required this.value,
  });

  @override
  State<_PocketAppInput> createState() => _PocketAppInputState();
}

class _PocketAppInputState extends State<_PocketAppInput>
    with WidgetsBindingObserver {
  late String _savedText;
  late final TextEditingController _controller;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _savedText = widget.value;
    _controller = TextEditingController(text: widget.value);
    _focus = FocusNode()..addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!_focus.hasFocus) _commit();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _commit();
  }

  void _commit() {
    final text = _controller.text;
    if (text == _savedText) return;
    if (widget.store.setPocketAppData(
      widget.appId,
      widget.component.id,
      text,
    )) {
      _savedText = text;
    }
  }

  @override
  void didUpdateWidget(covariant _PocketAppInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && oldWidget.value != widget.value) {
      _savedText = widget.value;
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _commit();
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: TextField(
          controller: _controller,
          focusNode: _focus,
          maxLength: 1000,
          maxLines: 3,
          onSubmitted: (_) => _focus.unfocus(),
          onTapOutside: (_) => _focus.unfocus(),
          decoration: InputDecoration(
            labelText: widget.component.label.isEmpty
                ? '本地输入'
                : widget.component.label,
            border: const OutlineInputBorder(),
          ),
        ),
      );
}
