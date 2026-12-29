// Test entrypoint support only. The private, per-run test fixture is injected
// into the isolated debug cache over the authorized USB connection.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/io_client.dart';
import 'package:pocket_agent/api.dart';
import 'package:pocket_agent/capsule_import.dart';
import 'package:pocket_agent/model_nexus.dart';
import 'package:pocket_agent/models.dart';
import 'package:pocket_agent/p2_capsule.dart';
import 'package:pocket_agent/store.dart';

Future<void> checkComputer(AppStore store, void Function(String) log) async {
  if (!kDebugMode || !Platform.isAndroid) throw StateError('test package only');
  final cache =
      Directory('/data/user/0/com.pocketagent.pocket_agent.debug/cache');
  final input = File('${cache.path}/lumo1229_in.json');
  if (!await input.exists()) {
    log('HOST missing fixture');
    return;
  }
  if (await input.length() > 32768) throw StateError('invalid fixture');
  final request = jsonDecode(await input.readAsString()) as Map;
  await input.delete();
  final run = request['run'] as String;
  final password = request['password'] as String;
  final cipher = AndroidPassphraseCapsuleCipher();
  final timer = Stopwatch()..start();
  final decoded = await P2CapsuleCodec.open(
      capsule: request['capsule'] as String,
      passphrase: password,
      cipher: cipher);
  final preview = CapsuleImportPreview.inspect(decoded, store);
  if (preview.additions.length + preview.duplicates != 1 ||
      (decoded['plans'] as List).single['title'] != '合成迁移 $run' ||
      (decoded['plans'] as List).single['status'] != 'paused') {
    throw StateError('fixture mismatch');
  }
  await preview.apply(store);
  final plan = store.taskPlans.singleWhere((e) => e.title == '合成迁移 $run');
  if (plan.status != 'paused' ||
      store.themeMode != 'dark' ||
      store.fontScale != 1.15) {
    throw StateError('unexpected state');
  }
  log('029 PC_to_Android restored=true plans=1 elapsedMs=${timer.elapsedMilliseconds}');
  if (!store.updateTaskPlanStatus(plan.id, 'done')) throw StateError('update');
  await store.save(requireWrite: true);
  final response = await P2CapsuleCodec.seal(state: {
    'plans': [
      {
        'title': plan.title,
        'status': plan.status,
        'details': plan.details,
        'nextStep': plan.nextStep
      }
    ],
    'appearance': {'themeMode': store.themeMode, 'fontScale': store.fontScale}
  }, passphrase: password, cipher: cipher);
  final temp = File('${cache.path}/lumo1229_tmp.json');
  await temp.writeAsString(jsonEncode({'run': run, 'capsule': response}),
      flush: true);
  await temp.rename('${cache.path}/lumo1229_out.json');
  log('029 Android_to_PC sealed=true elapsedMs=${timer.elapsedMilliseconds}');

  if (request['base'] == null) return;
  final base = request['base'] as String;
  final uri = Uri.parse(base);
  if (uri.scheme != 'https' ||
      !const {'192.168.137.1', '127.0.0.1'}.contains(uri.host) ||
      uri.path != '/v1' ||
      !isSecureWorkstationBaseUrl(base)) {
    throw StateError('invalid destination');
  }
  final context = SecurityContext(withTrustedRoots: false)
    ..setTrustedCertificatesBytes(utf8.encode(request['cert'] as String));
  IOClient client() => IOClient(HttpClient(context: context)
    ..connectionTimeout = const Duration(seconds: 8)
    ..findProxy = (_) => 'DIRECT');
  ModelChannel channel(String id, String token, {String model = 'phi3:mini'}) =>
      ModelChannel(
          id: id,
          name: id,
          kind: 'workstation',
          baseUrl: base,
          model: model,
          apiKey: token,
          privacyTier: 'local',
          costTier: 0);
  final pc = channel('pc', request['token'] as String);
  final catalog = client();
  try {
    try {
      await ApiClient.listModels(channel('no', 'invalid-fixture-token'),
          requestClient: catalog);
      throw StateError('authentication required');
    } on ApiException catch (e) {
      if (e.statusCode != 401 || isRetryableApiError(e)) rethrow;
      log('015 unauthorized=401 retry=false');
    }
    final ids = await ApiClient.listModels(pc, requestClient: catalog);
    if (!ids.contains(pc.model)) throw StateError('model absent');
    log('015 catalog=true tls=true lan=${uri.host != '127.0.0.1'}');
  } finally {
    catalog.close();
  }
  Future<String> send(ModelChannel target) async {
    final transport = client();
    try {
      return await ApiClient.chatStream(
              channel: target,
              model: target.model,
              messages: [
                {
                  'role': 'user',
                  'content': 'What is 8 + 7? Respond with only the number.'
                }
              ],
              reasoningEffort: 'auto',
              requestClient: transport,
              requireDone: true,
              maxOutputTokens: 16)
          .map((d) => d.text)
          .join();
    } finally {
      transport.close();
    }
  }

  final sw = Stopwatch()..start();
  try {
    await send(pc);
    throw StateError('expected interrupted response');
  } catch (e) {
    if (!isRetryableApiError(e)) rethrow;
    log('015 disconnected=true retryable=true');
  }
  await Future<void>.delayed(apiRetryDelay(1));
  final recovered = await send(pc);
  if (!RegExp(r'\b15\b').hasMatch(recovered))
    throw StateError('unexpected local response');
  log('015 reconnected=true inference_correct=true elapsedMs=${sw.elapsedMilliseconds}');
  final primary = channel('offline', pc.apiKey, model: 'qa-offline');
  try {
    await send(primary);
    throw StateError('expected offline');
  } on ApiException catch (e) {
    if (e.statusCode != 503 || !isRetryableApiError(e)) rethrow;
  }
  final fallback = ModelNexusRouter.rankFallbacks(
      channels: [primary, pc],
      primary: primary,
      policy: ModelRoutePolicy.privacy,
      unavailableIds: {primary.id}).single;
  final alternate = await send(fallback);
  if (!RegExp(r'\b15\b').hasMatch(alternate))
    throw StateError('alternate failed');
  log('014 primary=503 fallback_policy=privacy fallback_local=true inference_correct=true');
}
