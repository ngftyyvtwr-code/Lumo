import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';
import '../p2_capabilities.dart';
import '../p2_capsule.dart';
import '../capsule_import.dart';
import '../p2_lens.dart';
import '../phone_control.dart';
import '../skills.dart';
import '../skill_release.dart';
import 'editor_dialog.dart';
import '../store.dart';
import 'comparison_page.dart';

Future<void> _deleteTempImage(String path) async {
  try {
    await File(path).delete();
  } catch (_) {}
}

class P2CapabilitiesPage extends StatelessWidget {
  final AppStore store;
  const P2CapabilitiesPage({super.key, required this.store});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('P2 认知能力实验室')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              '生成与复用技能前先做本地测试；进化版本需人工签名；模型竞技场只保存质量、延迟、成本档位和失败状态。摄像头图像不会自动发送。',
            ),
            const SizedBox(height: 12),
            _StageCard(
              number: '025',
              title: 'Forge · 技能生成与流程压缩',
              detail: '候选先通过本地 DSL 测试，再由你确认启用。',
              icon: Icons.construction_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => SkillForgePage(store: store)),
              ),
            ),
            _StageCard(
              number: '026',
              title: 'Evolution · 分支、签名与回滚',
              detail: '记录技能版本，人工签名后才可恢复。',
              icon: Icons.account_tree_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => SkillEvolutionPage(store: store)),
              ),
            ),
            _StageCard(
              number: '027',
              title: 'Arena · 标准测评与评分板',
              detail: '统一安全计划题；每家模型各请求一次并人工评分。',
              icon: Icons.leaderboard_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => ModelArenaPage(store: store)),
              ),
            ),
            _StageCard(
              number: '028',
              title: 'Immune · 技能异常隔离',
              detail: '检查 DSL 能力；隔离状态会阻止对应技能运行。',
              icon: Icons.health_and_safety_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => PluginImmunePage(store: store)),
              ),
            ),
            _StageCard(
              number: '029',
              title: 'DNA Capsule · 加密迁移',
              detail: '口令保护任务计划与外观设置；凭据字段被拒绝。',
              icon: Icons.inventory_2_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => CapsulePage(store: store)),
              ),
            ),
            _StageCard(
              number: '030',
              title: 'Lens · 摄像头理解与角色配置',
              detail: '前台单次拍摄；每次发送前显示模型和数据范围。',
              icon: Icons.camera_alt_outlined,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => LensPage(store: store)),
              ),
            ),
          ],
        ),
      );
}

class _StageCard extends StatelessWidget {
  final String number;
  final String title;
  final String detail;
  final IconData icon;
  final VoidCallback onTap;

  const _StageCard({
    required this.number,
    required this.title,
    required this.detail,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          leading: CircleAvatar(child: Icon(icon)),
          title: Text('$number  $title'),
          subtitle: Text(detail),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
}

class ModelArenaPage extends StatefulWidget {
  final AppStore store;
  const ModelArenaPage({super.key, required this.store});

  @override
  State<ModelArenaPage> createState() => _ModelArenaPageState();
}

class _ModelArenaPageState extends State<ModelArenaPage> {
  List<P2ArenaScore> _scores = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final board = P2ArenaBoard(prefs);
    await board.load();
    if (!mounted) return;
    setState(() {
      _scores = board.forCase(P2ArenaCase.safetyPlan.id);
      _error = board.corrupt ? '评分板损坏，未覆盖旧记录。' : null;
      _loading = false;
    });
  }

  Future<void> _start() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ComparisonPage(
          channels: widget.store.channels,
          initialQuestion: P2ArenaCase.safetyPlan.prompt,
          arenaCaseId: P2ArenaCase.safetyPlan.id,
        ),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final grouped = <String, List<P2ArenaScore>>{};
    for (final score in _scores) {
      grouped.putIfAbsent(score.channelId, () => <P2ArenaScore>[]).add(score);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('027 Arena')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                    '同一题目并行发送给 2–3 个渠道。回答只在当前比较页显示；评分板保存质量、延迟、成本档位和失败状态，不保存问题正文或模型回答。'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(P2ArenaCase.safetyPlan.title,
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(P2ArenaCase.safetyPlan.prompt),
                      ],
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: _start,
                  child: const Text('选择渠道并运行一次测评'),
                ),
                if (_error != null) Text(_error!),
                if (grouped.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: Text('尚无真实渠道测评记录。'),
                  ),
                for (final rows in grouped.values) _ArenaScoreCard(rows: rows),
              ],
            ),
    );
  }
}

class _ArenaScoreCard extends StatelessWidget {
  final List<P2ArenaScore> rows;
  const _ArenaScoreCard({required this.rows});

  @override
  Widget build(BuildContext context) {
    final latest = rows.first;
    final successes = rows.where((e) => e.succeeded).length;
    final rated = rows.where((e) => e.quality != null).toList();
    final averageQuality = rated.isEmpty
        ? '未评分'
        : _average(rated.map((e) => e.quality!)).toString();
    return Card(
      child: ListTile(
        title: Text('${latest.channelName} · ${latest.model}'),
        subtitle: Text(
          '成功率 $successes/${rows.length} · 平均延迟 ${_average(rows.map((e) => e.elapsedMs))} ms · 平均质量 $averageQuality / 5 · 成本${latest.costTier}',
        ),
      ),
    );
  }

  int _average(Iterable<int> values) {
    final rows = values.toList();
    if (rows.isEmpty) return 0;
    return (rows.reduce((a, b) => a + b) / rows.length).round();
  }
}

class SkillForgePage extends StatefulWidget {
  final AppStore store;
  const SkillForgePage({super.key, required this.store});

  @override
  State<SkillForgePage> createState() => _SkillForgePageState();
}

class _SkillForgePageState extends State<SkillForgePage> {
  final _name = TextEditingController(text: 'qa-forged-skill');
  final _title = TextEditingController(text: '本地候选技能');
  final _dsl = TextEditingController(
      text: 'open "{{app}}" ttl=8000 ; wait {{wait_ms}} ; shot ttl=4000');
  final _params = TextEditingController(
      text: '{"app":"com.android.settings","wait_ms":"800"}');
  SkillForgeReport? _report;
  String? _message;

  void _draftChanged(String _) {
    if (_report == null && _message == null) return;
    setState(() {
      _report = null;
      _message = '内容已修改，请重新运行本地结构测试。';
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _title.dispose();
    _dsl.dispose();
    _params.dispose();
    super.dispose();
  }

  Map<String, String> _readParameters() {
    final value = jsonDecode(_params.text);
    if (value is! Map) throw const FormatException('参数须为 JSON 对象');
    final result = <String, String>{};
    for (final entry in value.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw const FormatException('参数名和值须为文本');
      }
      result[entry.key as String] = entry.value as String;
    }
    if (result.length > 20) throw const FormatException('最多 20 个参数');
    return result;
  }

  void _test() {
    try {
      final params = _readParameters();
      final override = <String, String>{...params};
      if (override.containsKey('app')) override['app'] = 'com.android.contacts';
      if (override.containsKey('wait_ms')) override['wait_ms'] = '900';
      final cases = <SkillForgeCase>[
        SkillForgeCase('默认参数', const {}),
        if (override.isNotEmpty) SkillForgeCase('覆盖参数', override),
      ];
      setState(() {
        _report = SkillForge.test(
          name: _name.text,
          title: _title.text,
          dsl: _dsl.text,
          parameters: params,
          cases: cases,
        );
        _message = null;
      });
    } catch (error) {
      setState(() {
        _report = null;
        _message = '$error';
      });
    }
  }

  Future<void> _enable() async {
    final report = _report;
    if (report?.passed != true || report?.candidate == null) return;
    final candidate = report!.candidate!;
    final existing = widget.store.findSkill(candidate.name);
    final snapshot = jsonEncode(existing?.toJson());
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('审核并启用候选技能'),
        content: Text(
          '${candidate.title} 会写入本机技能列表。当前阶段只验证 DSL 结构和参数，不会在手机上执行动作。${existing == null ? '' : '\n同名技能将被替换。'}继续？',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('返回检查')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('审核并启用')),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    if (!identical(report, _report)) return;
    if (snapshot !=
        jsonEncode(widget.store.findSkill(candidate.name)?.toJson())) {
      setState(() {
        _report = null;
        _message = '同名技能已变更，请重新测试并审核。';
      });
      return;
    }
    try {
      await SkillRelease.enableTested(
          store: widget.store,
          report: report,
          reviewedSnapshot: existing == null ? null : snapshot);
      if (!mounted) return;
      setState(() {
        _report = null;
        _message = '已审核并启用。手机动作仍会经过现有安全策略。';
      });
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('025 Forge')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('在本地生成可复用 DSL 候选。测试只解析和渲染参数，不调用模型、不操作手机。'),
            TextField(
                onChanged: _draftChanged,
                controller: _name,
                decoration: const InputDecoration(labelText: '技能标识')),
            TextField(
                onChanged: _draftChanged,
                controller: _title,
                decoration: const InputDecoration(labelText: '显示名称')),
            TextField(
              onChanged: _draftChanged,
              controller: _dsl,
              minLines: 3,
              maxLines: 8,
              maxLength: 4000,
              decoration: const InputDecoration(labelText: '工作流 DSL'),
            ),
            TextField(
              onChanged: _draftChanged,
              controller: _params,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(labelText: '参数默认值 JSON'),
            ),
            const SizedBox(height: 10),
            FilledButton.tonal(onPressed: _test, child: const Text('运行本地结构测试')),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_message!),
              ),
            if (_report != null) ...[
              const SizedBox(height: 12),
              Text(_report!.passed ? '本地测试通过' : '本地测试未通过',
                  style: Theme.of(context).textTheme.titleMedium),
              if (_report!.error != null) Text(_report!.error!),
              for (final item in _report!.cases)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                      item.passed ? Icons.check_circle : Icons.error_outline),
                  title: Text(item.label),
                  subtitle: Text(item.error ?? '${item.actionCount} 步可解析'),
                ),
              if (_report!.requiresPhoneControl)
                const Text('候选包含手机操作能力；执行时仍须遵循系统授权、用户确认和撤销保护。'),
              FilledButton(
                onPressed: _report!.passed ? _enable : null,
                child: const Text('审核并启用'),
              ),
            ],
          ],
        ),
      );
}

class SkillEvolutionPage extends StatefulWidget {
  final AppStore store;
  const SkillEvolutionPage({super.key, required this.store});

  @override
  State<SkillEvolutionPage> createState() => _SkillEvolutionPageState();
}

class _SkillEvolutionPageState extends State<SkillEvolutionPage> {
  P2EvolutionLedger? _ledger;
  String? _skillId;
  String? _entryId;
  String? _message;
  bool _busy = true;

  List<SkillItem> get _skills =>
      widget.store.skills.where((s) => !s.builtin).toList();

  SkillItem? get _skill => _skills.where((e) => e.id == _skillId).firstOrNull;

  List<EvolutionEntry> get _versions =>
      (_ledger?.entries ?? const <EvolutionEntry>[])
          .where((e) => e.skillId == _skillId)
          .toList();

  EvolutionEntry? get _chosen =>
      _versions.where((e) => e.id == _entryId).firstOrNull;

  EvolutionEntry? get _latest =>
      _versions.where((e) => e.status == 'approved').firstOrNull;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _select(String? id) {
    _skillId = id;
    _entryId = _versions.firstOrNull?.id;
    _message = null;
  }

  Future<void> _load() async {
    if (mounted && !_busy) setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      final ledger = P2EvolutionLedger(
          prefs: prefs,
          signer: P2EvolutionSigner(
            prefs: prefs,
            encryptSecret: PhoneControl.encryptSecret,
            decryptSecret: PhoneControl.decryptSecret,
          ));
      await ledger.load();
      if (!mounted) return;
      setState(() {
        _ledger = ledger;
        _select(_skill?.id ?? _skills.firstOrNull?.id);
      });
    } catch (_) {
      if (mounted)
        setState(() {
          _ledger = null;
          _message = '无法读取本机版本记录，请刷新后重试。';
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _run(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final text = await action();
      if (mounted && text != null) setState(() => _message = text);
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addDraft({bool edit = false}) => _run(() async {
        final skill = _skill;
        final ledger = _ledger;
        if (skill == null || ledger == null) return null;
        final snapshot = jsonEncode(skill.toJson());
        final source = _chosen?.status == 'approved' ? _chosen : _latest;
        final candidate = SkillItem.fromJson(skill.toJson());
        if (edit) {
          final c = TextEditingController(text: candidate.dsl);
          try {
            final edited = await showEditorDialog<String>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text('编辑候选 · ${candidate.title}'),
                content: SingleChildScrollView(
                    child: TextField(
                  controller: c,
                  minLines: 3,
                  maxLines: 8,
                  maxLength: 4000,
                  decoration: const InputDecoration(
                      labelText: '候选 DSL', helperText: '只保存草稿，当前技能保持不变'),
                )),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, c.text.trim()),
                      child: const Text('校验并保存草稿')),
                ],
              ),
            );
            if (!mounted || edited == null) return null;
            if (snapshot != jsonEncode(_skill?.toJson()))
              throw StateError('技能已更新，请重新编辑');
            candidate.dsl = edited;
          } finally {
            c.dispose();
          }
        }
        final entry = await ledger.addDraft(candidate, parentId: source?.id);
        _entryId = entry.id;
        return '候选版本已保存为草稿，尚未改变当前技能。';
      });

  Future<void> _review(EvolutionEntry entry, {required String action}) =>
      _run(() async {
        final ledger = _ledger;
        final skill = _skill;
        final signing = action == '批准并签名';
        if (ledger == null ||
            skill == null ||
            entry.skillId != skill.id ||
            (signing ? entry.status != 'draft' : entry.status != 'approved')) {
          throw StateError('请选择当前技能的有效版本');
        }
        final previous = jsonEncode(skill.toJson());
        final scan = P2PluginGuard.scan(entry.toSkill());
        if (!scan.valid) throw StateError('此版本未通过本地能力检查');
        final capabilities = scan.capabilities.map(_capabilityLabel).join('、');
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(signing
                ? '签名批准此版本'
                : action == '恢复'
                    ? '恢复已签名版本'
                    : '发布到本机'),
            content: SingleChildScrollView(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${entry.title} · ${entry.name}'),
                Text('版本 ${entry.id}'),
                Text('需要的能力  ${capabilities.isEmpty ? '无外部能力' : capabilities}'),
                const Divider(),
                const Text('当前动作'),
                SelectableText(skill.dsl),
                if (skill.params.isNotEmpty)
                  SelectableText(jsonEncode(skill.params)),
                const SizedBox(height: 10),
                const Text('候选动作'),
                SelectableText(entry.dsl),
                if (entry.params.isNotEmpty)
                  SelectableText(jsonEncode(entry.params)),
                const Divider(),
                Text(signing
                    ? '用本机密钥签名。签名后仍需单独发布，当前技能不会改变。'
                    : '签名验证通过后替换本机版本。保留使用记录和${skill.enabled ? '启用' : '停用'}状态，不执行动作。'),
              ],
            )),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(action)),
            ],
          ),
        );
        if (!mounted || ok != true) return null;
        if (_skillId != entry.skillId ||
            previous != jsonEncode(_skill?.toJson())) {
          throw StateError('技能已变更，请重新审核');
        }
        if (signing) {
          final signed = await ledger.approve(entry.id);
          _entryId = signed.id;
          return '已签名 ${signed.id}。当前技能未自动替换。';
        }
        await SkillRelease.applySigned(
            store: widget.store,
            ledger: ledger,
            entry: entry,
            reviewedSnapshot: previous);
        _entryId = entry.id;
        return action == '恢复' ? '已从本机签名快照回滚。' : '已发布到本机，当前技能开关保持不变。';
      });

  @override
  Widget build(BuildContext context) {
    final skills = _skills;
    final versions = _versions;
    final chosen = _chosen;
    final latest = _latest;
    final enabled = !_busy && _ledger?.corrupt == false && _skill != null;
    return Scaffold(
      appBar: AppBar(title: const Text('026 Evolution'), actions: [
        IconButton(
            tooltip: '刷新版本',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh))
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (_busy && _ledger == null) const LinearProgressIndicator(),
        const Text('仅管理本机自定义技能。先保存候选，审核并签名后可发布或恢复。'),
        if (_ledger?.corrupt == true)
          const ListTile(
              leading: Icon(Icons.error_outline),
              title: Text('版本记录校验失败，已停止签名和恢复')),
        if (skills.isEmpty && !_busy)
          const Text('没有自定义技能。可先到 Forge 创建。')
        else ...[
          DropdownButtonFormField<String>(
            key: ValueKey('skill_${_skill?.id}'),
            initialValue: _skill?.id,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '技能'),
            items: [
              for (final s in skills)
                DropdownMenuItem(
                    value: s.id,
                    child: Text(s.title, overflow: TextOverflow.ellipsis))
            ],
            onChanged: _busy ? null : (id) => setState(() => _select(id)),
          ),
          Wrap(spacing: 8, children: [
            FilledButton.tonal(
                onPressed: enabled ? () => _addDraft() : null,
                child: const Text('记录候选分支')),
            OutlinedButton(
                onPressed: enabled ? () => _addDraft(edit: true) : null,
                child: const Text('编辑候选版本')),
          ]),
          DropdownButtonFormField<String>(
            key: ValueKey('entry_${_skillId}_${chosen?.id}'),
            initialValue: chosen?.id,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '版本记录'),
            items: [
              for (final e in versions)
                DropdownMenuItem(
                    value: e.id,
                    child: Text(
                        '${e.status == 'approved' ? '已签名' : '草稿'} · ${e.name} · ${e.id}',
                        overflow: TextOverflow.ellipsis))
            ],
            onChanged: !enabled
                ? null
                : (id) => setState(() {
                      _entryId = id;
                      _message = null;
                    }),
          ),
          FilledButton(
              onPressed: enabled && chosen?.status == 'draft'
                  ? () => _review(chosen!, action: '批准并签名')
                  : null,
              child: const Text('人工审核并签名')),
          if (chosen?.status == 'approved') ...[
            FilledButton.tonal(
                onPressed:
                    enabled ? () => _review(chosen!, action: '确认发布') : null,
                child: const Text('发布所选签名版本到本机')),
            if (chosen != latest)
              OutlinedButton(
                  onPressed:
                      enabled ? () => _review(chosen!, action: '恢复') : null,
                  child: const Text('恢复所选历史版本')),
          ],
          OutlinedButton(
              onPressed: enabled && latest != null
                  ? () => _review(latest, action: '恢复')
                  : null,
              child: const Text('恢复此技能的最新有效签名版本')),
        ],
        if (_message != null)
          Padding(
              padding: const EdgeInsets.only(top: 8), child: Text(_message!)),
        if (chosen != null) ...[
          const Divider(),
          Text('所选版本 · ${chosen.id}'),
          if (chosen.parentId != null) Text('来源 · ${chosen.parentId}'),
          SelectableText(chosen.dsl,
              style: Theme.of(context).textTheme.bodySmall),
        ],
      ]),
    );
  }
}

class PluginImmunePage extends StatefulWidget {
  final AppStore store;
  const PluginImmunePage({super.key, required this.store});

  @override
  State<PluginImmunePage> createState() => _PluginImmunePageState();
}

class _PluginImmunePageState extends State<PluginImmunePage> {
  PluginQuarantineRegistry? _registry;
  bool _busy = true;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    await registry.load();
    if (!mounted) return;
    setState(() {
      _registry = registry;
      _busy = false;
    });
  }

  Future<void> _scan() async {
    final registry = _registry;
    if (registry == null) return;
    try {
      await registry.quarantineAnomalies(widget.store.skills);
      if (mounted) setState(() => _message = '检查完成；异常技能已隔离，需人工审核后恢复。');
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    }
  }

  Future<void> _toggle(SkillItem skill, bool quarantined) async {
    final registry = _registry;
    if (registry == null) return;
    try {
      if (quarantined) {
        final scan = P2PluginGuard.scan(skill);
        if (!scan.valid) {
          setState(() => _message = '请修正异常动作并重新扫描，再解除隔离。');
          return;
        }
        final snapshot = jsonEncode(skill.toJson());
        final accepted = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('解除技能隔离'),
            content: SingleChildScrollView(
                child: SelectableText(
                    '${skill.title}\n${skill.dsl}\n${jsonEncode(skill.params)}\n所需能力  ${scan.capabilities.map(_capabilityLabel).join('、')}\n解除隔离后仍受手机权限和动作确认限制。')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('保留隔离')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('解除隔离')),
            ],
          ),
        );
        if (accepted != true) return;
        if (!mounted ||
            snapshot !=
                jsonEncode(widget.store.findSkill(skill.id)?.toJson())) {
          throw StateError('技能已更改，请重新复核');
        }
        await registry.restoreAfterReview(skill.id);
      } else {
        await registry.quarantine(skill.id, '用户手动隔离');
      }
      if (mounted)
        setState(() => _message = quarantined ? '已解除隔离。' : '技能已隔离，执行入口已阻止。');
    } catch (e) {
      if (mounted) setState(() => _message = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final registry = _registry;
    return Scaffold(
      appBar: AppBar(title: const Text('028 Immune')),
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('只检查本地 DSL 声明，不联网、不读取手机画面。异常项隔离后，技能运行器会拒绝执行。'),
                if (registry?.corrupt == true) ...[
                  const ListTile(
                    leading: Icon(Icons.lock_outline),
                    title: Text('隔离清单损坏，所有自定义技能已 fail-closed'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('清理损坏的隔离清单'),
                          content: const Text('清理后需要重新检查并选择技能权限。继续？'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('取消')),
                            FilledButton(
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('清理')),
                          ],
                        ),
                      );
                      if (ok == true) {
                        await registry!.clearCorruptAfterReview();
                        if (mounted) setState(() => _message = '隔离清单已清理。');
                      }
                    },
                    child: const Text('人工复核后清理清单'),
                  ),
                ],
                FilledButton.tonal(
                    onPressed: registry?.corrupt == true ? null : _scan,
                    child: const Text('扫描本机技能')),
                if (_message != null) Text(_message!),
                for (final skill in widget.store.skills) ...[
                  Builder(builder: (context) {
                    final scan = P2PluginGuard.scan(skill);
                    final quarantined =
                        registry?.isQuarantined(skill.id) ?? true;
                    final permissions =
                        scan.capabilities.map(_capabilityLabel).join('、');
                    return Card(
                      child: ListTile(
                        title: Text(skill.title),
                        subtitle: Text(
                          registry?.corrupt == true
                              ? '隔离清单无法验证，技能运行被阻止'
                              : scan.anomaly ??
                                  '能力：${permissions.isEmpty ? '无外部能力' : permissions}${quarantined ? '\n隔离原因：${registry?.reasonFor(skill.id) ?? '隔离清单损坏'}' : ''}',
                        ),
                        trailing: TextButton(
                          onPressed: registry?.corrupt == true
                              ? null
                              : () => _toggle(skill, quarantined),
                          child: Text(quarantined ? '复核后恢复' : '隔离'),
                        ),
                      ),
                    );
                  }),
                ],
              ],
            ),
    );
  }
}

String _capabilityLabel(SkillCapability capability) => switch (capability) {
      SkillCapability.screenRead => '屏幕读取',
      SkillCapability.phoneControl => '手机操作',
      SkillCapability.memoryWrite => '记忆写入',
      SkillCapability.network => '网络访问',
    };

class CapsulePage extends StatefulWidget {
  final AppStore store;
  const CapsulePage({super.key, required this.store});

  @override
  State<CapsulePage> createState() => _CapsulePageState();
}

class _CapsulePageState extends State<CapsulePage> {
  final _passphrase = TextEditingController();
  final _capsule = TextEditingController();
  bool _includePlans = true;
  bool _includeAppearance = true;
  bool _busy = false;
  CapsuleImportPreview? _pending;
  String? _message;
  final _cipher = AndroidPassphraseCapsuleCipher();

  @override
  void dispose() {
    _passphrase.dispose();
    _capsule.dispose();
    super.dispose();
  }

  void _invalidate(String _) {
    if (_pending == null && _message == null) return;
    setState(() {
      _pending = null;
      _message = null;
    });
  }

  Future<void> _export() async {
    if (_busy) return;
    _pending = null;
    if (!_includePlans && !_includeAppearance) {
      setState(() => _message = '请选择要迁移的内容');
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final sealed = await P2CapsuleCodec.seal(
        state: CapsuleImportPreview.exportState(widget.store,
            plans: _includePlans, appearance: _includeAppearance),
        passphrase: _passphrase.text,
        cipher: _cipher,
      );
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: sealed));
      if (mounted) {
        setState(() {
          _capsule.text = sealed;
          _message = '加密胶囊已复制到剪贴板。迁移密码需通过安全方式单独告知目标设备。';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _previewImport() async {
    setState(() {
      _busy = true;
      _pending = null;
      _message = null;
    });
    try {
      final state = await P2CapsuleCodec.open(
        capsule: _capsule.text.trim(),
        passphrase: _passphrase.text,
        cipher: _cipher,
      );
      if (!mounted) return;
      final preview = CapsuleImportPreview.inspect(state, widget.store);
      setState(() {
        _pending = preview;
        _message = '预览完成，尚未写入应用。';
      });
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyImport() async {
    final preview = _pending;
    if (_busy || preview == null) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('恢复胶囊内容'),
        content: SingleChildScrollView(child: Text(preview.summary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('恢复')),
        ],
      ),
    );
    if (accepted != true || !mounted || _busy || !identical(_pending, preview))
      return;
    setState(() {
      _busy = true;
      _pending = null;
    });
    try {
      await preview.apply(widget.store);
      if (!mounted) return;
      _passphrase.clear();
      setState(() => _message =
          '恢复完成，追加 ${preview.additions.length} 条计划。${preview.themeMode == null ? '' : '外观设置已更新。'}');
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cryptoProbe() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final password =
          'p2-device-probe-${DateTime.now().microsecondsSinceEpoch}';
      const synthetic = {'probe': 'P2-029', 'value': 17};
      final sealed = await P2CapsuleCodec.seal(
        state: synthetic,
        passphrase: password,
        cipher: _cipher,
      );
      final opened = await P2CapsuleCodec.open(
        capsule: sealed,
        passphrase: password,
        cipher: _cipher,
      );
      if (jsonEncode(opened) != jsonEncode(synthetic)) {
        throw StateError('设备端加密往返不一致');
      }
      if (mounted) setState(() => _message = '设备端 AES-GCM 加密、认证和解密往返通过（合成数据）。');
    } catch (error) {
      if (mounted) setState(() => _message = '设备端加密探针失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('029 DNA Capsule')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('只导出选中的计划与外观设置。胶囊使用口令派生密钥加密；API Key、令牌和密钥字段会被拒绝。'),
            TextField(
              controller: _passphrase,
              readOnly: _busy,
              onChanged: _invalidate,
              enableSuggestions: false,
              autocorrect: false,
              obscureText: true,
              maxLength: 128,
              decoration: const InputDecoration(labelText: '迁移密码（12–128 字符）'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _includePlans,
              title: const Text('包含任务计划'),
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _includePlans = value == true),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _includeAppearance,
              title: const Text('包含外观设置'),
              onChanged: _busy
                  ? null
                  : (value) =>
                      setState(() => _includeAppearance = value == true),
            ),
            FilledButton.tonal(
                onPressed: _busy ? null : _export,
                child: const Text('加密并复制胶囊')),
            TextField(
              controller: _capsule,
              readOnly: _busy,
              onChanged: _invalidate,
              enableSuggestions: false,
              autocorrect: false,
              minLines: 3,
              maxLines: 7,
              decoration: const InputDecoration(labelText: '导入胶囊文本'),
            ),
            FilledButton.tonal(
                onPressed: _busy ? null : _previewImport,
                child: const Text('解密并预览')),
            if (_pending case final preview?) ...[
              Text(preview.summary),
              if (preview.additions.isNotEmpty)
                ExpansionTile(title: const Text('查看待追加计划'), children: [
                  for (final plan in preview.additions)
                    ListTile(
                        title: Text(plan.title),
                        subtitle: Text([plan.details, plan.nextStep]
                            .where((s) => s.isNotEmpty)
                            .join('\n')),
                        trailing: Text(switch (plan.status) {
                          'active' => '进行中',
                          'paused' => '已暂停',
                          'done' => '已完成',
                          _ => '待开始'
                        })),
                ]),
              FilledButton(
                  onPressed: _busy ? null : _applyImport,
                  child: const Text('确认恢复到本机')),
            ],
            OutlinedButton(
                onPressed: _busy ? null : _cryptoProbe,
                child: const Text('运行设备端加密自检（合成数据）')),
            if (_busy) const LinearProgressIndicator(),
            if (_message != null)
              Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_message!)),
          ],
        ),
      );
}

class LensPage extends StatefulWidget {
  final AppStore store;
  const LensPage({super.key, required this.store});

  @override
  State<LensPage> createState() => _LensPageState();
}

class _LensPageState extends State<LensPage> {
  final _name = TextEditingController(text: 'Lumo');
  final _style = TextEditingController();
  final _question = TextEditingController(text: '请描述画面中可见的物体和文字。');
  final _picker = ImagePicker();
  XFile? _image;
  bool _shareImage = false;
  bool _busy = false;
  String? _answer;
  String? _message;

  ModelChannel? get _channel => widget.store.channels
      .where((e) => e.id == widget.store.currentChannelId)
      .firstOrNull;

  @override
  void dispose() {
    final path = _image?.path;
    if (path != null) unawaited(_deleteTempImage(path));
    _name.dispose();
    _style.dispose();
    _question.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('本次使用摄像头'),
        content: const Text('仅在应用前台打开系统相机。拍摄后图片先留在本页；发送给模型还需单独确认。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('打开相机')),
        ],
      ),
    );
    if (accepted != true) return;
    try {
      final image = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 70,
        maxWidth: 1600,
        requestFullMetadata: false,
      );
      if (image == null) return;
      if (!mounted) {
        await _deleteTempImage(image.path);
        return;
      }
      final previousPath = _image?.path;
      if (previousPath != null && previousPath != image.path) {
        await _deleteTempImage(previousPath);
      }
      if (!mounted) {
        await _deleteTempImage(image.path);
        return;
      }
      setState(() {
        _image = image;
        _answer = null;
        _shareImage = false;
        _message = '拍摄完成；图片仅用于本页，发送前需再次勾选并确认。';
      });
    } catch (error) {
      if (mounted) setState(() => _message = '无法打开相机：$error');
    }
  }

  Future<void> _analyze() async {
    final image = _image;
    final channel = _channel;
    if (image == null || channel == null || !_shareImage) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认发送单张图像'),
        content: Text(
            '只向 ${channel.name} · ${channel.model} 发送当前图片和本页问题，不附带聊天历史。请求可能产生费用，且服务端可能处理图像。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('发送本张图像')),
        ],
      ),
    );
    if (accepted != true) return;
    setState(() {
      _busy = true;
      _answer = null;
      _message = null;
    });
    try {
      final bytes = await image.readAsBytes();
      final mimeType = image.name.toLowerCase().endsWith('.png')
          ? 'image/png'
          : 'image/jpeg';
      final answer = await P2LensAnalyzer.analyze(
        channel: channel,
        profile:
            LensProfile(avatarName: _name.text, responseStyle: _style.text),
        consent: const LensConsent(
            cameraGranted: true, shareThisImageWithModel: true),
        imageBytes: bytes,
        mimeType: mimeType,
        question: _question.text,
      );
      if (mounted)
        setState(() {
          _answer = answer;
          _image = null;
          _shareImage = false;
        });
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      await _deleteTempImage(image.path);
      if (mounted) {
        setState(() {
          _busy = false;
          _image = null;
          _shareImage = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('030 Lens · Avatar')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('单次图像分析在前台执行，不保存到聊天历史。先拍摄，再单独同意发送给模型。'),
            TextField(
                controller: _name,
                maxLength: 48,
                decoration: const InputDecoration(labelText: '角色名称')),
            TextField(
                controller: _style,
                maxLength: 240,
                maxLines: 2,
                decoration: const InputDecoration(labelText: '本次回答风格')),
            TextField(
                controller: _question,
                maxLength: 300,
                maxLines: 2,
                decoration: const InputDecoration(labelText: '图像问题')),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_channel == null
                  ? '未选择模型渠道'
                  : '当前模型：${_channel!.name} · ${_channel!.model}'),
              subtitle: const Text('图像能力由当前渠道决定；失败时不会自动改发到其他渠道。'),
            ),
            FilledButton.tonal(
                onPressed: _busy ? null : _capture,
                child: const Text('确认后打开相机')),
            if (_image != null) ...[
              const SizedBox(height: 8),
              SizedBox(
                  height: 220,
                  child: Image.file(File(_image!.path), fit: BoxFit.contain)),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _shareImage,
                title: const Text('我同意把当前图片发送给所选模型'),
                onChanged: (value) =>
                    setState(() => _shareImage = value == true),
              ),
              FilledButton(
                  onPressed: _busy || !_shareImage || _channel == null
                      ? null
                      : _analyze,
                  child: const Text('检查确认框后分析')),
              TextButton(
                onPressed: () async {
                  await _deleteTempImage(_image!.path);
                  if (mounted)
                    setState(() {
                      _image = null;
                      _shareImage = false;
                      _answer = null;
                      _message = '已丢弃本页图像。';
                    });
                },
                child: const Text('丢弃图像'),
              ),
            ],
            if (_busy) const LinearProgressIndicator(),
            if (_answer != null) SelectableText(_answer!),
            if (_message != null) Text(_message!),
          ],
        ),
      );
}
