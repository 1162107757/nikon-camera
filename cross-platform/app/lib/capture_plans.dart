import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'camera_live.dart';
import 'creative_workflows.dart';
import 'domain.dart';
import 'theme.dart';
import 'workflow_archive.dart';
import 'capture_jobs_page.dart';

final _planWorkers = Expando<Future<void>>();
final _planNotices = Expando<Map<String, ValueNotifier<String>>>();
final _restoredPlanOwners = Expando<String>();
final _formatRestores = Expando<Future<void>>();
final _planSessions = Expando<Map<String, CreativePhotoSession>>();
ValueNotifier<String> capturePlanNotice(AppState state) =>
    (_planNotices[state] ??= {})[state.signedInOwner] ??= ValueNotifier('');

/// Restore once per account, so subsequent manual format choices remain usable.
Future<void> restoreCapturePlanFormat(AppState state) {
  final store = CreativeStore(state), live = state.cameraLive;
  if (_restoredPlanOwners[state] == store.owner) return _formatRestores[state]!;
  if (live.active || live.working) return Future<void>.value();
  _restoredPlanOwners[state] = store.owner;
  return _formatRestores[state] = _restoreCapturePlanFormat(state, store);
}

Future<void> _restoreCapturePlanFormat(
  AppState state,
  CreativeStore store,
) async {
  final live = state.cameraLive;
  final initial = live.selectedFormat;
  try {
    final plan = await activeCapturePlan(state);
    if (store.current && plan != null && live.selectedFormat == initial) {
      live.selectFormat(CameraLiveFormat.fromWire(plan.format));
    }
    if (store.current && state.ready && state.core.businessEnabled) {
      await recoverCaptureJobs(state);
    }
  } catch (failure) {
    if (store.current) {
      capturePlanNotice(state).value = '拍摄方案未能恢复，请重新选择：$failure';
    }
  }
}

CapturePlan? _capturePlan(Json data, String projectId) {
  final active = data['activePlan'];
  final all = [
    ...CapturePlan.defaults(),
    ...((data['plans'] as List?) ?? []).map((x) => CapturePlan(object(x))),
  ];
  var plan = all.where((x) => x.id == active).firstOrNull;
  final look = (data['projectLooks'] as Map?)?[projectId];
  if (projectId.isNotEmpty && look is Map) {
    final base = plan?.data ?? object(look['base']);
    plan = CapturePlan({
      ...base,
      'preset': look['preset'],
      'strength': look['strength'],
    });
  }
  plan?.validate();
  return plan;
}

Future<CapturePlan?> activeCapturePlan(
  AppState state, {
  String projectId = '',
}) async => _capturePlan(await CreativeStore(state).read(), projectId);

// A workbench preference or Nikon's send queue can override the idle selection.
CameraLiveFormat _currentCaptureFormat(CameraLive live) =>
    live.active || live.working ? live.receptionFormat : live.selectedFormat;

Future<CapturePlan> applyCapturePlanLook(
  AppState state, {
  required String projectId,
  required CapturePlan? expected,
  required String presetId,
  required int strength,
}) async {
  if (projectId.isEmpty) throw const AppFailure('请先打开拍摄项目。');
  late CapturePlan result;
  await CreativeStore(state).update((data) {
    final current = _capturePlan(data, projectId);
    if (!mapEquals(current?.data, expected?.data)) {
      throw const AppFailure('拍摄方案已变化，请重新打开定色。');
    }
    if (presetId.isNotEmpty && !state.presets.any((p) => p.id == presetId)) {
      throw const AppFailure('所选预设已不可用，请重新选择。');
    }
    final base =
        current?.data ??
        {
          'id': 'onsite',
          'name': '现场出片',
          'format': _currentCaptureFormat(state.cameraLive).name,
          'edge': 3000,
          'watermark': false,
        };
    result = CapturePlan({...base, 'preset': presetId, 'strength': strength});
    result.validate();
    final looks = object(data['projectLooks'] ?? {});
    looks[projectId] = {'base': base, 'preset': presetId, 'strength': strength};
    data['projectLooks'] = looks;
  });
  return result;
}

ValueListenable<int> captureJobsRevision(AppState state) =>
    CreativeStore(state).captureChanges;

String _captureKey(String path, String projectId) =>
    projectId.isEmpty ? path : '${Uri.encodeComponent(projectId)}|$path';

Future<Json?> captureJobForPhoto(
  AppState state,
  String sourcePath, {
  String projectId = '',
}) async {
  final jobs = object((await CreativeStore(state).read())['captureJobs'] ?? {});
  final scoped = _captureKey(sourcePath, projectId);
  final key = jobs.containsKey(scoped) ? scoped : sourcePath;
  final row = jobs[key];
  if (row is Map &&
      projectId.isNotEmpty &&
      row['projectId'] != null &&
      row['projectId'] != projectId) {
    return null;
  }
  return row is Map ? {...object(row), 'jobKey': key} : null;
}

Future<void> rememberCapturePlan(
  AppState state,
  Photo photo,
  CapturePlan plan, {
  String projectId = '',
}) async {
  plan.validate();
  final store = CreativeStore(state);
  await store.update((data) {
    final jobs = data['captureJobs'] is Map
        ? object(data['captureJobs'])
        : <String, dynamic>{};
    final starred = state.starredPhotos.contains(photo.starKey);
    final scoped = _captureKey(photo.path, projectId);
    final legacy = jobs[photo.path];
    if (projectId.isNotEmpty &&
        !jobs.containsKey(scoped) &&
        legacy is Map &&
        (legacy['projectId'] == null || legacy['projectId'] == projectId)) {
      // An interrupted receive can replay a receipt written before project keys
      // existed. Adopt it in place so its token, running worker and output survive.
      jobs[photo.path] = {
        ...object(legacy),
        'projectId': projectId,
        'starKey': photo.starKey,
      };
    } else {
      jobs.putIfAbsent(
        scoped,
        () => {
          'photo': {'name': photo.name, 'path': photo.path},
          'starKey': photo.starKey,
          if (projectId.isNotEmpty) 'projectId': projectId,
          'plan': workflowCopy(plan.data),
          'phase': plan.starredOnly && !starred ? 'awaitingStar' : 'queued',
          if (starred) 'priority': true,
          'created': DateTime.now().millisecondsSinceEpoch,
          'token': workflowId(),
        },
      );
    }
    if (jobs.length > 1000) {
      for (final key in jobs.keys.toList()) {
        if (jobs.length <= 1000) break;
        if ((jobs[key] as Map)['phase'] == 'complete') jobs.remove(key);
      }
    }
    data['captureJobs'] = jobs;
  });
}

/// Only promote queued work. A later unstar cannot cancel a running or completed export.
Future<void> promoteCaptureStars(AppState state, Set<String> stars) async {
  if (stars.isEmpty || state.core.root.isEmpty) return;
  final store = CreativeStore(state);
  bool matches(Object? row) =>
      row is Map &&
      stars.contains(row['starKey']) &&
      (row['phase'] == 'awaitingStar' ||
          (row['phase'] == 'queued' && row['priority'] != true));
  final initial = object((await store.read())['captureJobs'] ?? {});
  if (!initial.values.any(matches)) return;
  await store.update((data) {
    final jobs = object(data['captureJobs'] ?? {});
    for (final entry in jobs.entries.toList()) {
      if (matches(entry.value)) {
        jobs[entry.key] = {
          ...object(entry.value),
          'phase': 'queued',
          'priority': true,
        };
      }
    }
    data['captureJobs'] = jobs;
  });
  if (store.current) unawaited(resumeCapturePlans(state));
}

Future<void> recoverCaptureJobs(AppState state) async {
  final store = CreativeStore(state);
  final jobs = object((await store.read())['captureJobs'] ?? {});
  if (jobs.values.any(
    (row) =>
        row is Map &&
        (row['phase'] == 'awaitingStar' ||
            (row['phase'] == 'queued' &&
                row['starKey'] != null &&
                row['priority'] != true)),
  )) {
    // A process can exit after the native star has been saved but before its
    // capture job is promoted. Reconcile from the original library's durable star set.
    try {
      final result = await state.core.call('photo.stars', {
        'owner': store.owner,
      });
      if (!store.current) return;
      await promoteCaptureStars(
        state,
        Set<String>.from(result['keys'] as List),
      );
    } catch (failure) {
      if (store.current) {
        capturePlanNotice(state).value = '星标读取失败，可重新打开拍摄方案重试：$failure';
      }
    }
  }
  if (store.current) unawaited(resumeCapturePlans(state));
}

Future<void> changeCaptureJob(
  AppState state,
  String key, {
  required bool retry,
}) async {
  final store = CreativeStore(state);
  await store.update((data) {
    final jobs = object(data['captureJobs'] ?? {});
    if (jobs[key] is! Map) throw const AppFailure('出片任务已不存在。');
    final row = object(jobs[key]);
    if (retry && row['phase'] == 'awaitingStar') {
      throw const AppFailure('请先在工作台为这张原片加星。');
    }
    if (row['phase'] == 'complete' &&
        (!retry || state.photos.any((photo) => photo.path == row['output']))) {
      throw const AppFailure('成片已保存，可直接查看。');
    }
    row['phase'] = retry ? _retryPhase(state, row) : 'canceled';
    row['token'] = workflowId();
    row.remove('error');
    row.remove('output');
    row.remove('version');
    row.remove('completedAt');
    jobs[key] = row;
    data['captureJobs'] = jobs;
  });
  // This cancellation belongs solely to the export worker, never the camera session.
  await _planSessions[state]?['${store.owner}|$key']?.batch.cancel();
  if (retry && store.current) unawaited(resumeCapturePlans(state));
}

String _retryPhase(AppState state, Json row) =>
    row['plan'] is Map &&
        row['plan']['starredOnly'] == true &&
        !state.starredPhotos.contains(row['starKey'])
    ? 'awaitingStar'
    : 'queued';

Future<void> retryCapturePlans(AppState state) async {
  final store = CreativeStore(state);
  await store.update((data) {
    final jobs = object(data['captureJobs'] ?? {});
    for (final key in jobs.keys.toList()) {
      if (jobs[key] is! Map) continue;
      final row = object(jobs[key]);
      if (row['phase'] != 'failed') continue;
      jobs[key] = {
        ...row,
        'phase': _retryPhase(state, row),
        'token': workflowId(),
      }..remove('error');
    }
    data['captureJobs'] = jobs;
  });
  if (store.current) await resumeCapturePlans(state);
}

Future<void> deleteCapturePlan(AppState state, String id) async {
  if (!id.startsWith('saved_')) throw const AppFailure('内置方案不能删除。');
  await CreativeStore(state).update((data) {
    data['plans'] = (data['plans'] as List? ?? [])
        .map(object)
        .where((row) => row['id'] != id)
        .toList();
    if (data['activePlan'] == id) {
      data.remove('activePlan');
      data.remove('projectLooks');
    }
    // Every receipt has its own frozen plan, so existing jobs remain recoverable.
  });
}

Future<void> resumeCapturePlans(AppState state) {
  final store = CreativeStore(state),
      previous = _planWorkers[state] ?? Future<void>.value();
  final next = previous.then((_) async {
    if (!store.current) return;
    while (store.current) {
      final jobs = object((await store.read())['captureJobs'] ?? {});
      final candidates = jobs.entries.where((entry) {
        final row = entry.value;
        return row is! Map ||
            !const {
              'awaitingStar',
              'complete',
              'canceled',
              'failed',
            }.contains(row['phase']);
      });
      // Re-read priorities between exports, without interrupting a running job.
      final entry =
          candidates
              .where((e) => e.value is Map && e.value['priority'] == true)
              .firstOrNull ??
          candidates.firstOrNull;
      if (entry == null) return;
      if (!store.current) return;
      final saved = entry.value is Map
          ? object(entry.value)
          : <String, dynamic>{};
      if (entry.value is! Map) {
        await store.update((data) {
          final all = object(data['captureJobs']);
          if (all[entry.key] is Map) return;
          all[entry.key] = {'phase': 'failed', 'error': '任务记录损坏，请重新选择原片和方案。'};
          data['captureJobs'] = all;
        });
        continue;
      }
      final token = saved['token'];
      Future<bool> currentJob() async {
        if (!store.current) return false;
        final latest = object(
          (await store.read())['captureJobs'] ?? {},
        )[entry.key];
        return latest is Map &&
            latest['token'] == token &&
            !['canceled', 'complete', 'failed'].contains(latest['phase']);
      }

      if (!await currentJob()) continue;
      final sourcePath = saved['photo'] is Map
          ? saved['photo']['path']
          : entry.key;
      final original = state.photos
          .where((x) => x.path == sourcePath)
          .firstOrNull;
      if (original == null) {
        await store.update((data) {
          final all = object(data['captureJobs']);
          if (all[entry.key] is! Map ||
              (all[entry.key] as Map)['token'] != token) {
            return;
          }
          all[entry.key] = {
            ...object(all[entry.key]),
            'phase': 'failed',
            'error': '原片已不在应用相册中，无法继续出片。',
          };
          data['captureJobs'] = all;
        });
        continue;
      }
      CreativePhotoSession? session;
      try {
        final plan = CapturePlan(object(saved['plan']));
        plan.validate();
        session = CreativePhotoSession(state, [
          {'id': original.path, 'name': original.name},
        ], phone: false);
        (_planSessions[state] ??= {})['${store.owner}|${entry.key}'] = session;
        await store.update((data) {
          final all = object(data['captureJobs']);
          if (all[entry.key] is! Map ||
              (all[entry.key] as Map)['token'] != token) {
            return;
          }
          all[entry.key] = {...object(all[entry.key]), 'phase': 'processing'};
          data['captureJobs'] = all;
        });
        if (!await currentJob()) continue;
        capturePlanNotice(state).value = '${plan.name} · 正在处理 ${original.name}';
        final item = session.items.single, photo = await session.ensure(item);
        if (!await currentJob()) continue;
        // For RAW this identifies the prepared JPEG used by the renderer.
        final sourceSha = item.sourceSha;
        if (sourceSha == null ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(sourceSha)) {
          throw const AppFailure('原图校验失败，请重试出片。');
        }
        var recipe = Recipe().data;
        if (plan.preset.isNotEmpty) {
          // This job owns the recipe frozen at receipt time, including a RAW
          // carrier's neutral seed. Do not overwrite an existing editor draft.
          recipe = {
            ...recipe,
            'presetId': plan.preset,
            'strength': plan.strength,
          };
        }
        final outputRecipe = workflowCopy(recipe);
        if (plan.watermark) {
          outputRecipe['border'] = {
            'template': 4,
            'automatic': false,
            'brand': '',
            'model': plan.data['signature'] ?? 'Huevia',
            'fields': List.filled(5, ''),
            'visible': 0,
            'logo': 0,
          };
        }
        final output = await session.batch.call('media.export', {
          'path': photo.path,
          'owner': store.owner,
          'expectedSourceSha': sourceSha,
          'recipe': outputRecipe,
          'snapshot': true,
          'size': plan.edge == 0 ? 'full' : 'custom',
          if (plan.edge != 0) 'longEdge': plan.edge,
          'quality': 95,
        });
        session.check();
        if (!await currentJob()) continue;
        final name = captureOutputName(plan, original.id);
        final result = await state.importPhoto(
          XFile(output['path'] as String),
          displayName: name,
          isCurrent: () => store.current && !session!.batch.stopped,
          preserveExistingName: true,
        );
        session.check();
        if (!await currentJob()) continue;
        final alreadyOriginal =
            result.path == original.path || result.path == photo.path;
        if (!alreadyOriginal) {
          await state.updatePhoto(result, {
            'capturePlan': plan.name,
            'captureSource': original.path,
          });
        }
        var completed = false;
        await store.update((data) {
          final all = object(data['captureJobs']);
          if (all[entry.key] is! Map ||
              (all[entry.key] as Map)['token'] != token) {
            return;
          }
          all[entry.key] = {
            ...object(all[entry.key]),
            'phase': 'complete',
            'completedAt': DateTime.now().millisecondsSinceEpoch,
            'output': result.path,
            'version': output['id'],
          };
          completed = true;
          data['captureJobs'] = all;
        });
        if (store.current && completed) {
          capturePlanNotice(state).value = alreadyOriginal
              ? '${plan.name} · 成片与现有照片相同，已保留原片名称'
              : '${plan.name} · 成片已保存到应用相册';
        }
      } catch (failure) {
        if (await currentJob()) {
          await store.update((data) {
            final all = object(data['captureJobs']);
            if (all[entry.key] is! Map ||
                (all[entry.key] as Map)['token'] != token) {
              return;
            }
            all[entry.key] = {
              ...object(all[entry.key]),
              'phase': 'failed',
              'error': '$failure',
            };
            data['captureJobs'] = all;
          });
          capturePlanNotice(state).value =
              '${original.name} 出片未完成，可在拍摄方案中重试：$failure';
        }
      } finally {
        _planSessions[state]?.remove('${store.owner}|${entry.key}');
        await session?.close();
      }
    }
  });
  final settled = next.then<void>(
    (_) {},
    onError: (Object failure, StackTrace stack) {
      if (store.current) capturePlanNotice(state).value = '拍摄方案暂不可用：$failure';
    },
  );
  _planWorkers[state] = settled;
  return settled;
}

String captureOutputName(CapturePlan plan, String id) {
  final label = (plan.prefix.isEmpty ? plan.name : plan.prefix).replaceAll(
    RegExp(r'[\\/:*?"<>|\x00-\x1f]'),
    '_',
  );
  return '${label}_${id.split('.').first.padRight(8, '0').substring(0, 8)}.jpg';
}

class CapturePlansPage extends StatefulWidget {
  const CapturePlansPage({super.key, required this.state});
  final AppState state;
  @override
  State<CapturePlansPage> createState() => _CapturePlansPageState();
}

class _CapturePlansPageState extends State<CapturePlansPage> {
  late final store = CreativeStore(widget.state);
  late final name = TextEditingController(text: '人像外拍'),
      prefix = TextEditingController(text: '人像'),
      signature = TextEditingController(
        text: widget.state.session['user']?['nickname'] as String? ?? 'Huevia',
      );
  List<CapturePlan> plans = CapturePlan.defaults();
  String selected = 'portrait', format = 'mixed', preset = '', active = '';
  int edge = 3000, strength = 100;
  bool starredOnly = false, hasProjectLooks = false;
  bool watermark = false, busy = false, loading = true, accountChanged = false;
  String? error, message;
  @override
  void initState() {
    super.initState();
    widget.state.addListener(checkAccount);
    unawaited(load());
  }

  void checkAccount() {
    if (mounted && !store.current && !accountChanged) {
      setState(() => accountChanged = true);
    }
  }

  Future<void> load() async {
    try {
      final saved = await store.read();
      if (!mounted || !store.current) return;
      setState(() {
        plans = [
          ...CapturePlan.defaults(),
          ...((saved['plans'] as List?) ?? []).map(
            (x) => CapturePlan(object(x)),
          ),
        ];
        active = saved['activePlan'] as String? ?? '';
        hasProjectLooks = (saved['projectLooks'] as Map?)?.isNotEmpty == true;
      });
      final enabled = plans.where((x) => x.id == active).firstOrNull;
      select(
        enabled ??
            CapturePlan({
              ...plans.first.data,
              'format': _currentCaptureFormat(widget.state.cameraLive).name,
            }),
      );
      await recoverCaptureJobs(widget.state);
    } catch (f) {
      if (mounted) setState(() => error = '$f');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void select(CapturePlan plan) {
    setState(() {
      selected = plan.id;
      name.text = plan.name;
      prefix.text = plan.prefix;
      signature.text = plan.data['signature'] as String? ?? signature.text;
      format = plan.format;
      preset = widget.state.presets.any((x) => x.id == plan.preset)
          ? plan.preset
          : '';
      edge = plan.edge;
      strength = plan.strength;
      starredOnly = plan.starredOnly;
      watermark = plan.watermark;
      message = null;
    });
  }

  CapturePlan plan(String id) => CapturePlan({
    'id': id,
    'name': name.text.trim(),
    'prefix': prefix.text.trim(),
    'format': format,
    'preset': preset,
    'strength': strength,
    'starredOnly': starredOnly,
    'edge': edge,
    'watermark': watermark,
    'signature': signature.text.trim(),
  });
  Future<void> save({bool enable = false}) async {
    if (busy || !store.current) return;
    setState(() {
      busy = true;
      error = null;
      message = null;
    });
    try {
      final id = selected.startsWith('saved_')
          ? selected
          : 'saved_${DateTime.now().microsecondsSinceEpoch}';
      final value = plan(id);
      value.validate();
      if (signature.text.length > 96) throw const AppFailure('署名最多 96 个字符。');
      final live = widget.state.cameraLive;
      if (enable) {
        if (live.active || live.working) {
          if (live.receptionFormat.name != format) {
            throw const AppFailure('请先停止边拍边传，再切换接收格式。相机连接会保留。');
          }
        } else if (!live.selectFormat(CameraLiveFormat.fromWire(format))) {
          throw const AppFailure('传输任务正在结束，请稍后重试。');
        }
      }
      await store.update((data) {
        final list = ((data['plans'] as List?) ?? [])
            .map(object)
            .where((x) => x['id'] != id)
            .toList();
        if (list.length >= 40) throw const AppFailure('最多保存 40 个拍摄方案。');
        list.add(value.data);
        data['plans'] = list;
        if (enable) data['activePlan'] = id;
      });
      if (!mounted || !store.current) return;
      setState(() {
        plans = [...plans.where((x) => x.id != id), value];
        selected = id;
        if (enable) active = id;
        message = enable
            ? '已启用「${value.name}」，只处理之后接收的新照片。'
            : '方案已保存，可从我的方案中重新选择。';
      });
    } catch (f) {
      if (mounted) setState(() => error = '$f');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(checkAccount);
    name.dispose();
    prefix.dispose();
    signature.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('拍摄方案')),
    body: SafeArea(
      child: accountChanged
          ? const Center(child: Text('账号已切换，请返回后重新打开拍摄方案。'))
          : loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Text(
                  '保存传输格式、自动预设、命名与成片尺寸。启用后处理新照片，原片始终保留。',
                  style: TextStyle(
                    fontSize: 12,
                    color: HuePalette.of(context).secondary,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in plans)
                      ChoiceChip(
                        label: Text(
                          p.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        tooltip: p.name,
                        selected: selected == p.id,
                        onSelected: busy ? null : (_) => select(p),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: name,
                  enabled: !busy,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: '方案名称'),
                ),
                const SizedBox(height: 12),
                const Text('接收格式'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final f in CameraLiveFormat.values)
                      ChoiceChip(
                        label: Text(f.label),
                        selected: format == f.name,
                        onSelected: busy
                            ? null
                            : (_) => setState(() => format = f.name),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('capture-preset-$selected-$preset'),
                  initialValue: preset,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '新照片自动套用'),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('不自动套用')),
                    for (final p in widget.state.presets)
                      DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (v) => setState(() => preset = v ?? ''),
                ),
                const SizedBox(height: 12),
                const Text('自动出片范围'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final only in [false, true])
                      ChoiceChip(
                        key: ValueKey('capture-output-starred-$only'),
                        label: Text(only ? '仅星标出片' : '全部出片'),
                        selected: starredOnly == only,
                        onSelected: busy
                            ? null
                            : (_) => setState(() => starredOnly = only),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: prefix,
                  enabled: !busy,
                  maxLength: 30,
                  decoration: const InputDecoration(labelText: '成片文件名前缀'),
                ),
                DropdownButtonFormField<int>(
                  key: ValueKey('capture-size-$selected-$edge'),
                  initialValue: edge,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '成片尺寸'),
                  items: const [
                    DropdownMenuItem(value: 2048, child: Text('长边 2048')),
                    DropdownMenuItem(value: 3000, child: Text('长边 3000')),
                    DropdownMenuItem(value: 0, child: Text('原始尺寸')),
                  ],
                  onChanged: busy
                      ? null
                      : (v) => setState(() => edge = v ?? 3000),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('成片加署名水印'),
                  value: watermark,
                  onChanged: busy ? null : (v) => setState(() => watermark = v),
                ),
                if (watermark)
                  TextField(
                    controller: signature,
                    enabled: !busy,
                    maxLength: 96,
                    decoration: const InputDecoration(labelText: '署名'),
                  ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (message != null)
                  Text(
                    message!,
                    style: TextStyle(color: HuePalette.of(context).primary),
                  ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: busy || !store.current
                      ? null
                      : () => save(enable: true),
                  child: Text(busy ? '正在保存' : '启用此方案'),
                ),
                TextButton(
                  onPressed: busy ? null : save,
                  child: const Text('另存为我的方案'),
                ),
                if (active.isNotEmpty || hasProjectLooks)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            await store.update((data) {
                              data.remove('activePlan');
                              data.remove('projectLooks');
                            });
                            if (mounted) {
                              setState(() {
                                active = '';
                                hasProjectLooks = false;
                              });
                            }
                          },
                    child: const Text('停用自动出片方案'),
                  ),
                if (selected.startsWith('saved_'))
                  TextButton(
                    onPressed: busy || !store.current
                        ? null
                        : () async {
                            final yes = await showDialog<bool>(
                              context: context,
                              builder: (dialog) => AlertDialog(
                                scrollable: true,
                                title: const Text('删除这个拍摄方案？'),
                                content: const Text(
                                  '删除后将停用此方案，已接收的出片任务、原片和成片会保留。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, false),
                                    child: const Text('取消'),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, true),
                                    child: const Text('删除方案'),
                                  ),
                                ],
                              ),
                            );
                            if (yes != true || !mounted || !store.current) {
                              return;
                            }
                            setState(() => busy = true);
                            try {
                              await deleteCapturePlan(widget.state, selected);
                              await load();
                              if (mounted) {
                                setState(() => message = '方案已删除，已有任务和照片已保留。');
                              }
                            } catch (e) {
                              if (mounted) setState(() => error = '$e');
                            } finally {
                              if (mounted) setState(() => busy = false);
                            }
                          },
                    child: const Text('删除此方案'),
                  ),
                OutlinedButton.icon(
                  onPressed: busy || !store.current
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                CaptureJobsPage(state: widget.state),
                          ),
                        ),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('出片任务与成片记录'),
                ),
                const SizedBox(height: 12),
                ValueListenableBuilder(
                  valueListenable: capturePlanNotice(widget.state),
                  builder: (_, value, _) =>
                      Text(value, style: const TextStyle(fontSize: 12)),
                ),
                TextButton(
                  onPressed: busy || !store.current
                      ? null
                      : () => unawaited(retryCapturePlans(widget.state)),
                  child: const Text('重试未完成的出片'),
                ),
              ],
            ),
    ),
  );
}
