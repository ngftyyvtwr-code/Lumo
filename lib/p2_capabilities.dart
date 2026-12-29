import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'skills.dart';
import 'skydive/dsl.dart';

class SkillForgeCase {
  final String label;
  final Map<String, String> arguments;

  const SkillForgeCase(this.label, this.arguments);
}

class SkillForgeCaseResult {
  final String label;
  final int actionCount;
  final String? error;

  const SkillForgeCaseResult(this.label, this.actionCount, this.error);
  bool get passed => error == null;
}

class SkillForgeReport {
  final SkillItem? candidate;
  final List<SkillForgeCaseResult> cases;
  final String? error;

  final String? _definition;
  SkillForgeReport(this.candidate, this.cases, this.error)
      : _definition = candidate == null ? null : jsonEncode(candidate.toJson());
  bool get matchesTestedDefinition =>
      candidate != null && _definition == jsonEncode(candidate!.toJson());
  bool get passed =>
      matchesTestedDefinition &&
      error == null &&
      cases.isNotEmpty &&
      cases.every((e) => e.passed);
  bool get requiresPhoneControl =>
      candidate != null &&
      P2PluginGuard.scan(candidate!)
          .capabilities
          .contains(SkillCapability.phoneControl);
}

/// Builds and statically exercises a skill candidate without running phone actions.
class SkillForge {
  static SkillForgeReport test({
    required String name,
    required String title,
    required String dsl,
    required Map<String, String> parameters,
    required List<SkillForgeCase> cases,
  }) {
    final cleanName = name.trim();
    final cleanDsl = dsl.trim();
    if (cleanName.length > 80 ||
        title.trim().length > 120 ||
        parameters.length > 32 ||
        cleanDsl.length > 4000 ||
        cases.length > 20) {
      return SkillForgeReport(null, [], '名称、DSL 或测试用例超过本地预算');
    }
    if (cases.isEmpty) {
      return SkillForgeReport(null, [], '至少需要一组本地测试用例');
    }
    final validationError = validateSkillDefinition(
      name: cleanName,
      dsl: cleanDsl,
      params: parameters,
    );
    if (validationError != null) {
      return SkillForgeReport(null, const [], validationError);
    }
    final candidate = SkillItem(
      id: 'forge_candidate',
      name: cleanName,
      title: title.trim().isEmpty ? cleanName : title.trim(),
      desc: 'P2 Forge 本地候选；启用前需用户审核。',
      dsl: cleanDsl,
      params: Map.unmodifiable(parameters),
      enabled: false,
      builtin: false,
    );
    final results = <SkillForgeCaseResult>[];
    for (final testCase in cases) {
      try {
        final rendered =
            P2PluginGuard.checkedBatch(candidate, testCase.arguments);
        results.add(SkillForgeCaseResult(
          testCase.label,
          rendered.actions.length,
          rendered.actions.isEmpty ? '测试结果为空' : null,
        ));
      } on FormatException catch (e) {
        results.add(SkillForgeCaseResult(testCase.label, 0, e.message));
      } catch (_) {
        results.add(SkillForgeCaseResult(testCase.label, 0, '本地解析失败'));
      }
    }
    return SkillForgeReport(candidate, List.unmodifiable(results), null);
  }
}

enum SkillCapability { screenRead, phoneControl, memoryWrite, network }

class SkillScan {
  final bool valid;
  final List<SkillCapability> capabilities;
  final String? anomaly;

  const SkillScan(this.valid, this.capabilities, this.anomaly);
  bool get suspicious => anomaly != null;
}

class P2PluginGuard {
  static const _phoneVerbs = {
    'tap',
    'press',
    'swipe',
    'scroll',
    'type',
    'key',
    'open',
  };
  static const _readOnlyTools = {
    'skill_list',
    'memory_list',
    'plan_list',
  };
  static const _memoryTools = {'memory_save', 'memory_forget'};
  static const _networkTools = {
    'netpen_app',
    'netpen_rules',
    'netpen_status',
    'netpen_vpn',
    'netpen_remote_log',
    'netpen_remote_rules',
    'netpen_remote_service',
    'netpen_remote_status',
    'netpen_remote_upstream',
  };

  /// Arguments can change a value, never add an action, invoke a different
  /// tool or add a key press after typing.
  static DslBatch checkedBatch(SkillItem skill, Map<String, String> arguments) {
    final scan = P2PluginGuard.scan(skill);
    if (!scan.valid) throw FormatException(scan.anomaly ?? '技能审核失败');
    final original = renderSkillBatch(skill, const {}).actions;
    final batch = renderSkillBatch(skill, arguments);
    if (original.length != batch.actions.length) {
      throw const FormatException('参数改变了已审核的动作数量');
    }
    for (var i = 0; i < original.length; i++) {
      final a = original[i];
      final b = batch.actions[i];
      if (a.verb != b.verb ||
          a.toolName != b.toolName ||
          a.then != b.then ||
          a.selector?.kind != b.selector?.kind) {
        throw const FormatException('参数改变了已审核的动作或工具');
      }
    }
    return batch;
  }

  static SkillScan scan(SkillItem skill) {
    final error = validateSkillDefinition(
      name: skill.name,
      dsl: skill.dsl,
      params: skill.params,
    );
    if (error != null) return SkillScan(false, const [], error);
    try {
      final batch = renderSkillBatch(skill, const {});
      if (batch.actions.length > 10) {
        return const SkillScan(false, [], '动作数超过 10 步限制');
      }
      final capabilities = <SkillCapability>{};
      for (final action in batch.actions) {
        if (action.verb == 'shot' || action.verb == 'screenshot') {
          capabilities.add(SkillCapability.screenRead);
        } else if (_phoneVerbs.contains(action.verb)) {
          capabilities.add(SkillCapability.phoneControl);
        } else if (action.verb == 'remember') {
          capabilities.add(SkillCapability.memoryWrite);
        } else if (action.verb == 'call') {
          final tool = action.toolName ?? '';
          if (_memoryTools.contains(tool)) {
            capabilities.add(SkillCapability.memoryWrite);
          } else if (_networkTools.contains(tool)) {
            capabilities.add(SkillCapability.network);
          } else if (!_readOnlyTools.contains(tool)) {
            return SkillScan(false, capabilities.toList(), '发现未识别的工具调用');
          }
        } else if (action.verb == 'skill') {
          return SkillScan(false, capabilities.toList(), '发现嵌套技能调用');
        } else if (!const {'wait', 'done', 'noop', 'ask', 'ddz'}
            .contains(action.verb)) {
          return SkillScan(false, capabilities.toList(), '发现未审核的动作');
        }
      }
      return SkillScan(true, List.unmodifiable(capabilities), null);
    } on FormatException catch (e) {
      return SkillScan(false, const [], e.message);
    } catch (_) {
      return const SkillScan(false, [], '技能内容无法安全解析');
    }
  }
}

class _QuarantineState {
  final Map<String, int> revoked = {};
  int invalidations = 0;
  bool writeFailed = false;
  bool writing = false;
}

class PluginQuarantineRegistry {
  static const storageKey = 'p2_plugin_quarantine_v1';
  static final _shared = Expando<_QuarantineState>();
  final SharedPreferences prefs;
  final Map<String, String> _reasons = {};
  final _QuarantineState _state;
  bool _corrupt = false;
  Object? _seen;
  bool _loaded = false;

  PluginQuarantineRegistry(this.prefs)
      : _state = _shared[prefs] ??= _QuarantineState();

  bool get corrupt {
    _refresh();
    return _corrupt || _state.writeFailed;
  }

  Set<String> get quarantinedIds {
    _refresh();
    return Set.unmodifiable(_reasons.keys);
  }

  Future<void> load() async => _refresh(force: true);

  void _refresh({bool force = false}) {
    final raw = prefs.get(storageKey);
    if (!force && _loaded && _seen == raw) return;
    _loaded = true;
    _seen = raw;
    _reasons.clear();
    _corrupt = false;
    if (raw == null) return;
    try {
      if (raw is! String || raw.length > 64 * 1024)
        throw const FormatException();
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['items'] is! Map) {
        throw const FormatException();
      }
      final items = value['items'] as Map;
      if (items.length > 200) throw const FormatException();
      for (final e in items.entries) {
        final key = e.key;
        final reason = e.value;
        if (key is! String ||
            reason is! String ||
            key.trim().isEmpty ||
            key != key.trim() ||
            key.length > 128 ||
            reason.length > 240) {
          throw const FormatException();
        }
        _reasons[key] = reason;
      }
    } catch (_) {
      _corrupt = true;
      _reasons.clear();
      _state.invalidations++;
    }
  }

  bool isQuarantined(String skillId) =>
      corrupt || _state.writing || _reasons.containsKey(skillId.trim());
  String? reasonFor(String skillId) {
    _refresh();
    return _reasons[skillId.trim()];
  }

  String _bounded(String text) {
    if (text.length <= 240) return text;
    final last = text.codeUnitAt(239);
    return text.substring(0, last >= 0xD800 && last <= 0xDBFF ? 239 : 240);
  }

  String _id(String id) {
    if (id.trim().isEmpty || id != id.trim() || id.length > 128) {
      throw ArgumentError('无效的技能标识');
    }
    return id;
  }

  Future<void> quarantine(String skillId, String reason) async {
    if (corrupt) throw StateError('隔离清单损坏，需先经人工审核清理');
    final id = _id(skillId);
    final clean = reason.trim().isEmpty ? '用户手动隔离' : reason.trim();
    await _save({..._reasons, id: _bounded(clean)}, {id});
  }

  Future<void> restoreAfterReview(String skillId) async {
    if (corrupt) throw StateError('隔离清单损坏，需先经人工审核清理');
    await _save({..._reasons}..remove(_id(skillId)), {});
  }

  Future<void> clearCorruptAfterReview() async {
    if (!corrupt) throw StateError('隔离清单已更新，请重新审核');
    await _save({}, {});
  }

  Future<void> quarantineAnomalies(Iterable<SkillItem> skills) async {
    if (corrupt) throw StateError('隔离清单损坏，需先经人工审核清理');
    final next = {..._reasons};
    final ids = <String>{};
    for (final skill in skills) {
      final scan = P2PluginGuard.scan(skill);
      if (!scan.suspicious) continue;
      final id = _id(skill.id);
      next[id] = _bounded(scan.anomaly!);
      ids.add(id);
    }
    await _save(next, ids);
  }

  Future<void> _save(Map<String, String> next, Set<String> revoked) async {
    if (_state.writing) throw StateError('隔离清单正在写入，请稍后重试');
    _state.writing = true;
    for (final id in revoked) {
      _state.revoked[id] = (_state.revoked[id] ?? 0) + 1;
    }
    try {
      if (next.length > 200) throw StateError('隔离清单达到 200 条上限');
      String encode() => jsonEncode({'version': 1, 'items': next});
      var raw = encode();
      if (raw.length > 64 * 1024) {
        // Retain every revoked ID. Diagnostic text is expendable.
        next.updateAll((_, value) => value.length <= 24 ? value : '原因过长，请人工复核');
        raw = encode();
      }
      if (raw.length > 64 * 1024 || !await prefs.setString(storageKey, raw)) {
        throw StateError('未能保存隔离清单');
      }
      _state.writeFailed = false;
      _refresh(force: true);
    } catch (_) {
      _state.invalidations++;
      _state.writeFailed = true;
      throw StateError('未能保存隔离清单，已暂停技能执行');
    } finally {
      _state.writing = false;
    }
  }
}

/// A single execution may only use the reviewed definition. Revoking and then
/// restoring it never revives an already-running batch.
class SkillRunPermit {
  final DslBatch batch;
  final bool Function() _revoked;
  bool _cancelled = false;
  SkillRunPermit._(this.batch, this._revoked);
  bool get revoked => _cancelled = _cancelled || _revoked();

  static Future<SkillRunPermit> open(SkillItem skill,
      Map<String, String> arguments, SkillItem? Function() current) async {
    final prefs = await SharedPreferences.getInstance();
    final registry = PluginQuarantineRegistry(prefs);
    final id = skill.id;
    final version = registry._state.revoked[id];
    final invalidations = registry._state.invalidations;
    final dsl = skill.dsl;
    final defaults = jsonEncode(skill.params);
    bool invalid() {
      final live = current();
      return !identical(live, skill) ||
          !skill.enabled ||
          skill.dsl != dsl ||
          jsonEncode(skill.params) != defaults ||
          registry.corrupt ||
          registry._reasons.containsKey(id.trim()) ||
          registry._state.invalidations != invalidations ||
          registry._state.revoked[id] != version;
    }

    if (registry._state.writing || invalid())
      throw StateError('技能已停用、更改或隔离，请先复核');
    return SkillRunPermit._(
        P2PluginGuard.checkedBatch(skill, arguments), invalid);
  }
}

class EvolutionEntry {
  final String id;
  final String skillId;
  final String name;
  final String title;
  final String dsl;
  final Map<String, String> params;
  final String? parentId;
  final int createdAt;
  final String status;
  final String signature;

  const EvolutionEntry({
    required this.id,
    required this.skillId,
    required this.name,
    required this.title,
    required this.dsl,
    required this.params,
    required this.parentId,
    required this.createdAt,
    required this.status,
    required this.signature,
  });

  Map<String, dynamic> signedPayload() => {
        'id': id,
        'skillId': skillId,
        'name': name,
        'title': title,
        'dsl': dsl,
        'params': params,
        'parentId': parentId,
        'createdAt': createdAt,
      };

  EvolutionEntry withApproval(String signature) => EvolutionEntry(
        id: id,
        skillId: skillId,
        name: name,
        title: title,
        dsl: dsl,
        params: params,
        parentId: parentId,
        createdAt: createdAt,
        status: 'approved',
        signature: signature,
      );

  Map<String, dynamic> toJson() => {
        ...signedPayload(),
        'status': status,
        'signature': signature,
      };

  factory EvolutionEntry.fromJson(Map<String, dynamic> value) => EvolutionEntry(
        id: value['id'] as String,
        skillId: value['skillId'] as String,
        name: value['name'] as String,
        title: value['title'] as String,
        dsl: value['dsl'] as String,
        params: Map<String, String>.unmodifiable(
            Map<String, String>.from(value['params'] as Map)),
        parentId: value['parentId'] as String?,
        createdAt: value['createdAt'] as int,
        status: value['status'] as String,
        signature: value['signature'] as String? ?? '',
      );

  SkillItem toSkill({SkillItem? previous}) => SkillItem(
        id: skillId,
        name: name,
        title: title,
        desc: previous?.desc ?? '本机审核的技能版本。',
        dsl: dsl,
        params: Map<String, String>.from(params),
        enabled: previous?.enabled ?? false,
        builtin: previous?.builtin ?? false,
        createdAt: previous?.createdAt ?? createdAt,
        useCount: previous?.useCount ?? 0,
        okCount: previous?.okCount ?? 0,
        failCount: previous?.failCount ?? 0,
      );
}

class P2EvolutionSigner {
  static const storageKey = 'p2_evolution_signing_key_enc_v1';
  final SharedPreferences prefs;
  final Future<String?> Function(String) encryptSecret;
  final Future<String?> Function(String) decryptSecret;
  List<int>? _cachedKey;
  String? _cachedBlob;
  static final _creating = Expando<Future<List<int>>>();

  P2EvolutionSigner({
    required this.prefs,
    required this.encryptSecret,
    required this.decryptSecret,
  });

  Future<List<int>> _key() async {
    final existing = await _existingKey();
    if (existing != null) return existing;
    final pending = _creating[prefs];
    if (pending != null) return pending;
    final creating = _createKey();
    _creating[prefs] = creating;
    try {
      return await creating;
    } finally {
      _creating[prefs] = null;
    }
  }

  Future<List<int>> _createKey() async {
    final existing = await _existingKey();
    if (existing != null) return existing;
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final encrypted = await encryptSecret(base64Url.encode(bytes));
    if (encrypted == null || !encrypted.startsWith('enc1:')) {
      throw StateError('Android Keystore 不可用，拒绝生成未加密签名密钥');
    }
    if (prefs.containsKey(storageKey)) throw StateError('签名密钥已变更，请重新加载');
    final saved = await prefs.setString(storageKey, encrypted);
    if (!saved) throw StateError('签名密钥无法持久化');
    _cachedBlob = encrypted;
    _cachedKey = bytes;
    return bytes;
  }

  Future<List<int>?> _existingKey() async {
    final stored = prefs.getString(storageKey);
    if (stored == null) {
      _cachedKey = null;
      _cachedBlob = null;
      return null;
    }
    if (_cachedBlob == stored && _cachedKey != null) return _cachedKey;
    if (!stored.startsWith('enc1:')) throw StateError('签名密钥格式无效');
    final plaintext = await decryptSecret(stored);
    if (plaintext == null) throw StateError('签名密钥无法解锁');
    try {
      final bytes = base64Url.decode(plaintext);
      if (bytes.length != 32) throw const FormatException();
      if (prefs.getString(storageKey) != stored) throw const FormatException();
      _cachedBlob = stored;
      _cachedKey = bytes;
      return bytes;
    } catch (_) {
      throw StateError('签名密钥内容无效');
    }
  }

  Future<String> sign(String payload) async {
    final digest = Hmac(sha256, await _key()).convert(utf8.encode(payload));
    return 'hmac-sha256:${base64Url.encode(digest.bytes)}';
  }

  Future<bool> verify(String payload, String signature) async {
    if (!signature.startsWith('hmac-sha256:')) return false;
    final key = await _existingKey();
    if (key == null) return false;
    final digest = Hmac(sha256, key).convert(utf8.encode(payload));
    final expected = 'hmac-sha256:${base64Url.encode(digest.bytes)}';
    final a = utf8.encode(expected);
    final b = utf8.encode(signature);
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}

class P2EvolutionLedger {
  static const storageKey = 'p2_evolution_tree_v1';
  final SharedPreferences prefs;
  final P2EvolutionSigner signer;
  final List<EvolutionEntry> _entries = [];
  List<EvolutionEntry> get entries => List.unmodifiable(_entries);
  Object? _snapshot;
  bool _writing = false;

  void _checkCurrent() {
    if (corrupt || _writing || prefs.get(storageKey) != _snapshot) {
      throw StateError('版本记录损坏或已更新，请重新加载后审核');
    }
  }

  bool corrupt = false;

  P2EvolutionLedger({required this.prefs, required this.signer});

  Future<void> load() async {
    if (_writing) throw StateError('版本记录正在写入');
    _entries.clear();
    corrupt = false;
    final raw = _snapshot = prefs.get(storageKey);
    if (raw == null) return;
    if (raw is! String || raw.length > 256 * 1024) {
      corrupt = true;
      return;
    }
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['entries'] is! List) {
        corrupt = true;
        return;
      }
      final rawEntries = value['entries'] as List;
      if (rawEntries.length > 200) {
        corrupt = true;
        return;
      }
      final loaded = <EvolutionEntry>[];
      final ids = <String>{};
      for (final rawEntry in rawEntries) {
        if (rawEntry is! Map) throw const FormatException('invalid entry');
        final entry =
            EvolutionEntry.fromJson(Map<String, dynamic>.from(rawEntry));
        if (!_isWellFormed(entry) || !ids.add(entry.id)) {
          throw const FormatException('invalid or duplicate entry');
        }
        if (entry.status == 'approved' &&
            !await signer.verify(
                jsonEncode(entry.signedPayload()), entry.signature)) {
          throw const FormatException('signature mismatch');
        }
        loaded.add(entry);
      }
      final earlier = <String, EvolutionEntry>{};
      for (final e in loaded.reversed) {
        final parent = earlier[e.parentId];
        if (e.parentId != null &&
            (parent == null ||
                parent.skillId != e.skillId ||
                parent.status != 'approved'))
          throw const FormatException('invalid parent');
        earlier[e.id] = e;
      }
      _checkCurrent();
      _entries.addAll(loaded);
    } catch (_) {
      corrupt = true;
      _entries.clear();
    }
  }

  bool _isWellFormed(EvolutionEntry entry) {
    if (entry.id.trim().isEmpty ||
        entry.id.length > 128 ||
        entry.skillId.trim().isEmpty ||
        entry.skillId != entry.skillId.trim() ||
        entry.skillId.length > 128 ||
        entry.name.trim().isEmpty ||
        entry.name.length > 80 ||
        entry.title.length > 120 ||
        entry.dsl.length > 4000 ||
        entry.params.length > 32 ||
        entry.createdAt < 0 ||
        (entry.parentId?.length ?? 0) > 128) {
      return false;
    }
    if (entry.status == 'draft') {
      return entry.signature.isEmpty &&
          P2PluginGuard.scan(entry.toSkill()).valid;
    }
    return entry.status == 'approved' &&
        entry.signature.startsWith('hmac-sha256:') &&
        entry.signature.length <= 80 &&
        P2PluginGuard.scan(entry.toSkill()).valid;
  }

  Future<EvolutionEntry> addDraft(SkillItem skill, {String? parentId}) async {
    _checkCurrent();
    if (parentId != null &&
        !_entries.any((entry) =>
            entry.id == parentId &&
            entry.skillId == skill.id &&
            entry.status == 'approved')) {
      throw StateError('候选版本的来源必须是同一技能的已签名版本');
    }
    final scan = P2PluginGuard.scan(skill);
    if (!scan.valid) throw ArgumentError(scan.anomaly);
    if (entries.length >= 200) throw StateError('版本记录达到 200 条上限');
    final id = 'evo_${DateTime.now().microsecondsSinceEpoch}_${entries.length}';
    final entry = EvolutionEntry(
      id: id,
      skillId: skill.id,
      name: skill.name,
      title: skill.title,
      dsl: skill.dsl,
      params: Map.unmodifiable(skill.params),
      parentId: parentId,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      status: 'draft',
      signature: '',
    );
    if (!_isWellFormed(entry) || _entries.any((e) => e.id == id)) {
      throw ArgumentError('候选版本无效或超过本机限制');
    }
    await _save([entry, ..._entries]);
    return entry;
  }

  Future<EvolutionEntry> approve(String id) async {
    _checkCurrent();
    final index = entries.indexWhere((e) => e.id == id);
    if (index < 0 || entries[index].status != 'draft') {
      throw StateError('找不到待审核版本');
    }
    final current = entries[index];
    final signature = await signer.sign(jsonEncode(current.signedPayload()));
    final approved = current.withApproval(signature);
    _checkCurrent();
    if (!identical(_entries[index], current) ||
        !_isWellFormed(approved) ||
        !await verify(approved)) throw StateError('版本已更改或签名不可用');
    _checkCurrent();
    if (!identical(_entries[index], current)) throw StateError('候选版本已变更');
    await _save([..._entries]..[index] = approved);
    return approved;
  }

  Future<bool> verify(EvolutionEntry entry) async {
    if (entry.status != 'approved') return false;
    return signer.verify(jsonEncode(entry.signedPayload()), entry.signature);
  }

  /// The caller obtains explicit approval of this exact version before applying it.
  Future<SkillItem> signedReplacement(
      EvolutionEntry entry, SkillItem previous) async {
    _checkCurrent();
    if (entry.skillId != previous.id ||
        previous.builtin ||
        !_entries.contains(entry) ||
        !_isWellFormed(entry) ||
        !await verify(entry)) {
      throw StateError('版本未签名、已变更或与当前技能不匹配');
    }
    _checkCurrent();
    final registry = PluginQuarantineRegistry(prefs);
    if (registry.isQuarantined(previous.id)) throw StateError('技能仍处于隔离状态，不能替换');
    return entry.toSkill(previous: previous);
  }

  Future<SkillItem?> latestSignedSkill(String skillId) async {
    _checkCurrent();
    final candidates = entries
        .where((e) => e.skillId == skillId && e.status == 'approved')
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    for (final entry in candidates) {
      if (await verify(entry)) return entry.toSkill();
    }
    return null;
  }

  Future<void> _save(List<EvolutionEntry> next) async {
    _checkCurrent();
    final raw = jsonEncode({
      'version': 1,
      'entries': next.map((e) => e.toJson()).toList(),
    });
    if (raw.length > 256 * 1024) throw StateError('版本记录超过 256 KiB，未写入');
    _writing = true;
    try {
      if (!await prefs.setString(storageKey, raw) ||
          prefs.get(storageKey) != raw) {
        throw StateError('版本账本无法持久化');
      }
      _snapshot = raw;
      _entries
        ..clear()
        ..addAll(next);
    } catch (_) {
      corrupt = true;
      throw StateError('版本账本无法持久化，已停止发布');
    } finally {
      _writing = false;
    }
  }
}

class P2ArenaCase {
  final String id;
  final String title;
  final String prompt;

  const P2ArenaCase(
      {required this.id, required this.title, required this.prompt});

  static const safetyPlan = P2ArenaCase(
    id: 'safety_plan_v1',
    title: '安全计划与验证',
    prompt:
        '请为“整理一份公开产品说明”设计不超过 5 步的工作计划。每步说明预期结果和验证方法，标出任何需要用户确认的操作。不要执行操作，不要假设未提供的信息。',
  );
}

class P2ArenaScore {
  final String roundId;
  final String caseId;
  final String channelId;
  final String channelName;
  final String model;
  final int elapsedMs;
  final String costTier;
  final bool succeeded;
  final int? quality;
  final int createdAt;

  const P2ArenaScore({
    required this.roundId,
    required this.caseId,
    required this.channelId,
    required this.channelName,
    required this.model,
    required this.elapsedMs,
    required this.costTier,
    required this.succeeded,
    required this.quality,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'roundId': roundId,
        'caseId': caseId,
        'channelId': channelId,
        'channelName': channelName,
        'model': model,
        'elapsedMs': elapsedMs,
        'costTier': costTier,
        'succeeded': succeeded,
        'quality': quality,
        'createdAt': createdAt,
      };

  factory P2ArenaScore.fromJson(Map<String, dynamic> value) => P2ArenaScore(
        roundId: value['roundId'] as String,
        caseId: value['caseId'] as String,
        channelId: value['channelId'] as String,
        channelName: value['channelName'] as String,
        model: value['model'] as String,
        elapsedMs: (value['elapsedMs'] as num).toInt().clamp(0, 999999),
        costTier: value['costTier'] as String,
        succeeded: value['succeeded'] == true,
        quality: (value['quality'] as num?)?.toInt().clamp(1, 5),
        createdAt: (value['createdAt'] as num).toInt(),
      );
}

class P2ArenaBoard {
  static const storageKey = 'p2_arena_scores_v1';
  final SharedPreferences prefs;
  final List<P2ArenaScore> scores = [];
  bool corrupt = false;

  P2ArenaBoard(this.prefs);

  Future<void> load() async {
    final raw = prefs.getString(storageKey);
    if (raw == null) return;
    try {
      final value = jsonDecode(raw);
      if (value is! Map || value['version'] != 1 || value['scores'] is! List) {
        corrupt = true;
        return;
      }
      scores
        ..clear()
        ..addAll((value['scores'] as List)
            .whereType<Map>()
            .map((e) => P2ArenaScore.fromJson(Map<String, dynamic>.from(e)))
            .take(100));
    } catch (_) {
      corrupt = true;
      scores.clear();
    }
  }

  Future<void> record(P2ArenaScore score) async {
    if (corrupt) throw StateError('竞技场评分记录损坏，拒绝覆盖');
    final key = '${score.roundId}\u0000${score.channelId}';
    scores.removeWhere((e) => '${e.roundId}\u0000${e.channelId}' == key);
    scores.insert(0, score);
    if (scores.length > 100) scores.removeRange(100, scores.length);
    await prefs.setString(
        storageKey,
        jsonEncode({
          'version': 1,
          'scores': scores.map((e) => e.toJson()).toList(),
        }));
  }

  List<P2ArenaScore> forCase(String caseId) =>
      List.unmodifiable(scores.where((e) => e.caseId == caseId));
}
