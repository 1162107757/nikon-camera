import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'domain.dart';
import 'export_album.dart';
import 'camera_transfer.dart';
import 'original_files.dart';
import 'saved_photo_result.dart';
import 'theme.dart';
import 'widgets.dart';

/// Persistent intentions belong to shared storage; a transport reply alone
/// cannot complete a queue item. Native camera.download writes the SHA receipt.
class CameraDownloads extends ChangeNotifier with WidgetsBindingObserver {
  CameraDownloads(this.state) {
    _stopRevision = state.connectionProtection.stopRevision;
    state.addListener(accountChanged);
    state.connectionProtection.addListener(protectionChanged);
    WidgetsBinding.instance.addObserver(this);
  }
  final AppState state;
  List<Json> queues = [];
  List<Json> issues = [];
  Json? current;
  String? error, job;
  String? _jobOperation;
  String? get pendingCameraJob =>
      _jobOperation?.startsWith('camera.') == true ? job : null;
  String phase = 'idle';
  int index = 0, received = 0, total = 0;
  bool busy = false, stopped = false, alive = true, bindingNeeded = false;
  int generation = 0;
  int _restoreRevision = 0;
  int _stopRevision = 0;
  String owner = '';
  String _transportSession = '';
  String get activeSession => _transportSession.isNotEmpty
      ? _transportSession
      : current?['session'] as String? ?? '';
  Future<void>? running;
  Completer<void>? _stopCompletion;
  int _stoppingRunEpoch = -1;
  Set<String> _stopCancelledJobs = {};
  String _runningQueueId = '';
  StreamSubscription<dynamic>? events;
  bool foreground = true;
  String get currentOwner => state.session['user']?['id'] as String? ?? '';
  List<Json> get items =>
      (current?['items'] as List? ?? []).map(object).toList();
  int get done => items
      .where((row) => row['phase'] == 'completed' || row['phase'] == 'skipped')
      .length;
  void changed() {
    if (alive) notifyListeners();
  }

  void check(int epoch) {
    if (!alive ||
        stopped ||
        generation != epoch ||
        owner != currentOwner ||
        state.session['logoutPending'] == true) {
      throw const AppFailure('下载队列已暂停或账号已变化。');
    }
  }

  Future<Json> call(String op, Json payload, int epoch) async {
    check(epoch);
    final identity = 'camera-queue-${DateTime.now().microsecondsSinceEpoch}';
    job = identity;
    _jobOperation = op;
    try {
      final result = await state.core.call(op, payload, identity);
      check(epoch);
      return result;
    } finally {
      if (job == identity) {
        job = null;
        _jobOperation = null;
      }
    }
  }

  Future<void> restore() async {
    final expected = currentOwner;
    final expectedGeneration = generation;
    final revision = ++_restoreRevision;
    final result = await state.core.call('downloads.list', {'owner': expected});
    if (!alive ||
        expectedGeneration != generation ||
        revision != _restoreRevision ||
        expected != currentOwner ||
        state.session['logoutPending'] == true) {
      return;
    }
    queues = (result['items'] as List).map(object).toList();
    issues = (result['issues'] as List? ?? []).map(object).toList();
    if (!busy) owner = expected;
    changed();
  }

  Future<void> create(Json status, List<Json> selection, Json target) async {
    if (busy || state.cameraLiveActive || state.cameraManualTransferActive) {
      throw const AppFailure('请先停止当前相机传输。');
    }
    if (status['connected'] != true || selection.isEmpty) {
      throw const AppFailure('请先连接相机并选择照片。');
    }
    final expected = currentOwner;
    final value = await state.core.call('downloads.create', {
      'owner': expected,
      'cameraId': status['downloadCameraId'],
      'session': status['session'],
      'trusted': status['downloadTrusted'] == true,
      'items': selection,
      'target': target,
    });
    if (!alive ||
        expected != currentOwner ||
        state.session['logoutPending'] == true) {
      throw const AppFailure('账号已改变，下载队列未显示。');
    }
    current = value;
    await restore();
  }

  Future<void> resume(String id) {
    if (busy ||
        !alive ||
        state.cameraLiveActive ||
        state.cameraManualTransferActive) {
      return Future.value();
    }
    owner = currentOwner;
    _stopRevision = state.connectionProtection.stopRevision;
    stopped = false;
    bindingNeeded = false;
    error = null;
    final epoch = ++generation;
    _transportSession = '';
    _runningQueueId = id;
    _stopCompletion = null;
    _stopCancelledJobs = {};
    busy = true;
    phase = 'preparing';
    final future = run(id, epoch);
    running = future;
    changed();
    return _settledRun(future, epoch);
  }

  Future<void> _settledRun(Future<void> future, int epoch) async {
    try {
      await future;
    } finally {
      final stopping = _stopCompletion;
      if (stopping != null && _stoppingRunEpoch == epoch) {
        await stopping.future;
      }
    }
  }

  Future<void> run(String id, int epoch) async {
    String? itemId;
    final runEvents = state.core.operationProgress.listen((event) {
      if (!busy ||
          generation != epoch ||
          stopped ||
          event is! Map ||
          event['jobId'] != job ||
          phase != 'receiving') {
        return;
      }
      final value = event['progress'];
      if (value is num && value.isFinite && value >= 0 && value <= 1) {
        final bytes = (total * value).round();
        if (bytes >= received) {
          received = bytes;
          changed();
        }
      }
    }, onError: (_) {});
    events = runEvents;
    try {
      current = await call('downloads.get', {'owner': owner, 'id': id}, epoch);
      final target = object(current!['target']);
      final systemOnly = target['kind'] == 'systemOnly';
      final system = systemOnly || target['kind'] == 'system';
      if (system) {
        final permission = await state.core.gallerySavePermission();
        check(epoch);
        if (permission['granted'] != true) {
          throw const AppFailure('请允许保存照片，或改从应用原图选择其他位置。');
        }
        if (state.core.platform == 'ios') {
          var access = await state.core.call('gallery.access');
          check(epoch);
          if (!['full', 'limited'].contains(access['access'])) {
            access = await state.core.galleryPermission();
            check(epoch);
          }
          if (!['full', 'limited'].contains(access['access'])) {
            throw const AppFailure('队列保存需要可读授权以核对原字节，也可选择 Files 文件夹。');
          }
        }
      }
      await state.connectionProtection.setActive('downloads', true);
      check(epoch);
      current = await call('downloads.resume', {
        'owner': owner,
        'id': id,
      }, epoch);
      for (index = 0; index < items.length; index++) {
        check(epoch);
        final row = items[index];
        if (row['phase'] == 'completed' || row['phase'] == 'skipped') continue;
        itemId = row['id'] as String;
        received = 0;
        total = row['bytes'] as int;
        Json receipt;
        if (row['receipt'] is Map) {
          receipt = object(row['receipt']);
          phase = 'validating';
          changed();
        } else {
          phase = 'checking';
          changed();
          final status = await call('camera.status', {}, epoch);
          if (status['connected'] != true) {
            throw const AppFailure('请重新连接原相机后继续；已完成的照片会保留。');
          }
          _transportSession = status['session'] as String? ?? '';
          if (status['downloadCameraId'] != current!['cameraId'] ||
              !(current!['trusted'] == true &&
                      status['downloadTrusted'] == true ||
                  status['session'] == current!['session'])) {
            bindingNeeded = true;
            throw const AppFailure('相机身份或会话已变化，请先核对当前相机。');
          }
          Json? match;
          var offset = 0;
          do {
            final found = await call('camera.resolve', {
              'session': status['session'],
              'descriptor': row['descriptor'],
              'handle': row['handle'],
              'offset': offset,
            }, epoch);
            if (found['match'] is Map) {
              match = object(found['match']);
              break;
            }
            if (found['hasMore'] != true) break;
            final next = found['nextOffset'];
            if (next is! int || next <= offset) {
              throw const AppFailure('相机目录核对没有继续前进，请重新读取。');
            }
            offset = next;
          } while (true);
          if (match == null) throw const AppFailure('原照片已移除或描述已变化，未下载其他同名照片。');
          current = await call('downloads.item', {
            'owner': owner,
            'id': id,
            'itemId': itemId,
            'phase': 'receiving',
          }, epoch);
          phase = 'receiving';
          changed();
          receipt = await call('camera.download', {
            'owner': owner,
            'queueId': id,
            'itemId': itemId,
            'session': status['session'],
            'handle': match['handle'],
            'raw': row['raw'] == true,
          }, epoch);
          // Re-read the native durable receipt rather than completing from a
          // transient reply. A killed Dart isolate resumes at this point.
          current = await call('downloads.get', {
            'owner': owner,
            'id': id,
          }, epoch);
          final stored = items.firstWhere(
            (value) => value['id'] == itemId,
          )['receipt'];
          if (stored is! Map || stored['sha256'] != receipt['sha256']) {
            throw const AppFailure('接收收据尚未保存，队列保持未完成。');
          }
          receipt = object(stored);
        }
        final path = receipt['path'], sha = receipt['sha256'];
        final extension = row['raw'] == true ? 'nef' : 'jpg';
        if (path is! String ||
            sha is! String ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha) ||
            !p.isWithin(
              p.join(
                state.core.root,
                systemOnly ? 'camera-downloads' : 'originals',
              ),
              path,
            ) ||
            p.basename(path) !=
                (systemOnly ? '$itemId-$sha.$extension' : '$sha.$extension') ||
            receipt['bytes'] != total ||
            receipt['raw'] != row['raw'] ||
            !await File(path).exists()) {
          throw const AppFailure('已接收的原件记录无效，请核对原文件。');
        }
        received = total;
        if (!systemOnly) {
          phase = 'importing';
          changed();
          final info = await call('media.info', {'path': path}, epoch);
          final capturedAt = receipt['capturedAt'] ?? row['capturedAt'];
          info['cameraSource'] = {
            'cameraId': current!['cameraId'],
            'descriptor': row['descriptor'],
            'storage': row['storage'],
            'trusted': current!['trusted'] == true,
            if (capturedAt is String && capturedAt.isNotEmpty)
              'capturedAt': capturedAt,
            'receivedAt': DateTime.now().millisecondsSinceEpoch,
          };
          await state.registerPhoto(path, row['name'] as String, info);
          check(epoch);
        }
        Json? publication;
        if (target['kind'] != 'app') {
          phase = 'publishing';
          changed();
          publication = await call(
            target['kind'] == 'folder'
                ? 'files.publishOriginal'
                : 'gallery.publishOriginal',
            {
              'owner': owner,
              'path': path,
              'expectedSourceSha': sha,
              'filename': row['name'],
              'operationId': itemId,
              if (target['kind'] == 'folder') 'targetId': target['id'],
              if (systemOnly) 'queueId': id,
              if (system && target['albumPath'] != null)
                'albumPath': target['albumPath'],
              if (system && target['albumId'] != null)
                'albumId': target['albumId'],
              'verifyReadback': true,
            },
            epoch,
          );
        }
        current = await call('downloads.item', {
          'owner': owner,
          'id': id,
          'itemId': itemId,
          'phase': 'completed',
          'publication': ?publication,
        }, epoch);
      }
      current = await call('downloads.finish', {
        'owner': owner,
        'id': id,
      }, epoch);
      phase = 'done';
    } catch (failure) {
      if (alive && generation == epoch && owner == currentOwner) {
        if (!stopped) error = '$failure';
        phase = 'paused';
        try {
          if (!stopped && itemId != null) {
            final text = '$failure';
            final failed = await state.core.call('downloads.item', {
              'owner': owner,
              'id': id,
              'itemId': itemId,
              'phase': 'failed',
              'error': text.length > 500 ? text.substring(0, 500) : text,
            });
            if (generation != epoch) return;
            current = failed;
          }
          final paused = await state.core.call('downloads.pause', {
            'owner': owner,
            'id': id,
          });
          if (generation == epoch) current = paused;
        } catch (_) {
          /* The original journal remains recoverable. */
        }
      }
    } finally {
      await runEvents.cancel();
      if (generation == epoch) {
        if (identical(events, runEvents)) events = null;
        job = null;
        _jobOperation = null;
        busy = false;
        await state.connectionProtection.setActive('downloads', false);
        if (alive && generation == epoch && owner == currentOwner) {
          try {
            await restore();
          } catch (_) {}
        }
        changed();
      }
    }
  }

  bool connectionLost({
    String? expectedSession,
    String reason = '相机已断开，重新连接后可继续下载，已完成的照片会保留。',
  }) {
    if (!alive ||
        !busy ||
        expectedSession != null && expectedSession != activeSession) {
      return false;
    }
    generation++;
    _stopCompletion = null;
    stopped = true;
    busy = false;
    job = null;
    _jobOperation = null;
    phase = 'paused';
    error = reason;
    bindingNeeded = true;
    final oldEvents = events;
    events = null;
    unawaited(oldEvents?.cancel());
    // Retire the local lease only. Closing/canceling an old camera job here
    // could otherwise reach a newly connected session.
    unawaited(state.connectionProtection.setActive('downloads', false));
    changed();
    return true;
  }

  Future<void> bindCurrent() async {
    if (!alive || busy || current == null) return;
    final expectedOwner = currentOwner;
    final expectedGeneration = generation;
    final expectedId = current!['id'];
    bool stillCurrent() =>
        alive &&
        !busy &&
        expectedOwner == currentOwner &&
        expectedGeneration == generation &&
        current?['id'] == expectedId &&
        state.session['logoutPending'] != true;
    final status = await state.core.call('camera.status');
    if (!stillCurrent()) return;
    if (status['connected'] != true) throw const AppFailure('请先连接并核对相机。');
    final result = await state.core.call('downloads.bind', {
      'owner': expectedOwner,
      'id': expectedId,
      'cameraId': status['downloadCameraId'],
      'session': status['session'],
      'trusted': status['downloadTrusted'] == true,
      'confirmed': true,
    });
    if (!stillCurrent()) return;
    current = result;
    bindingNeeded = false;
    error = null;
    changed();
  }

  Future<void> _cancelStoppingJob(
    int epoch,
    Completer<void> completion, {
    required bool preserveConnection,
  }) async {
    if (generation != epoch || !identical(_stopCompletion, completion)) return;
    final identity = job;
    if (identity == null ||
        preserveConnection && _jobOperation?.startsWith('camera.') == true ||
        !_stopCancelledJobs.add(identity)) {
      return;
    }
    try {
      await state.core.cancel(identity);
    } catch (_) {
      if (alive &&
          generation == epoch &&
          identical(_stopCompletion, completion) &&
          owner == currentOwner) {
        error = '停止请求未确认，正在等待当前任务结果。';
        changed();
      }
    }
  }

  Future<void> stop({bool preserveConnection = true}) async {
    final existing = _stopCompletion;
    if (existing != null) {
      if (!preserveConnection) {
        await _cancelStoppingJob(
          generation,
          existing,
          preserveConnection: false,
        );
      }
      await existing.future;
      return;
    }
    if (!busy) return;
    final pending = running;
    final stoppedOwner = owner, stoppedId = _runningQueueId;
    final stoppedEvents = events;
    _stoppingRunEpoch = generation;
    final epoch = ++generation;
    final completion = Completer<void>();
    _stopCompletion = completion;
    _stopCancelledJobs = {};
    stopped = true;
    phase = 'stopping';
    changed();
    bool currentStop() =>
        generation == epoch && identical(_stopCompletion, completion);
    try {
      await _cancelStoppingJob(
        epoch,
        completion,
        preserveConnection: preserveConnection,
      );
      if (!currentStop()) return;
      try {
        await pending;
      } catch (_) {
        // The retired run retains its own error and original-file receipt.
      }
      if (!currentStop()) return;
      if (stoppedId.isNotEmpty &&
          stoppedOwner == currentOwner &&
          state.session['logoutPending'] != true) {
        try {
          final paused = await state.core.call('downloads.pause', {
            'owner': stoppedOwner,
            'id': stoppedId,
          });
          if (!currentStop()) return;
          current = paused;
        } catch (_) {
          // Native received-file receipts remain recoverable on the next read.
        }
      }
      if (!currentStop()) return;
      await state.connectionProtection.setActive('downloads', false);
      if (!currentStop()) return;
      if (identical(events, stoppedEvents)) events = null;
      job = null;
      _jobOperation = null;
      _runningQueueId = '';
      busy = false;
      phase = 'paused';
      changed();
      if (alive && stoppedOwner == currentOwner && currentStop()) {
        try {
          await restore();
        } catch (_) {}
      }
    } finally {
      if (!completion.isCompleted) completion.complete();
      if (identical(_stopCompletion, completion)) _stopCompletion = null;
    }
  }

  Future<void> skip(String id, String itemId) async {
    if (!alive || busy || current?['id'] != id) return;
    final expectedOwner = currentOwner;
    final expectedGeneration = generation;
    final result = await state.core.call('downloads.item', {
      'owner': expectedOwner,
      'id': id,
      'itemId': itemId,
      'phase': 'skipped',
    });
    if (!alive ||
        busy ||
        expectedOwner != currentOwner ||
        expectedGeneration != generation ||
        current?['id'] != id ||
        state.session['logoutPending'] == true) {
      return;
    }
    current = result;
    await restore();
  }

  void accountChanged() {
    if (owner != currentOwner || state.session['logoutPending'] == true) {
      if (busy) unawaited(stop(preserveConnection: false));
      connectionLost(reason: '账号已变化，旧下载队列已停止。');
      ++generation;
      current = null;
      queues = [];
      issues = [];
      if (!busy) owner = currentOwner;
      changed();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    foreground = state == AppLifecycleState.resumed;
    protectionChanged();
  }

  void protectionChanged() {
    if (!alive) return;
    final revision = state.connectionProtection.stopRevision;
    if (revision > _stopRevision) {
      _stopRevision = revision;
      if (busy) {
        error = '已从系统通知停止下载队列。';
        unawaited(stop());
      }
      return;
    }
    if (!foreground && busy && !state.connectionProtection.backgroundAllowed) {
      unawaited(stop());
    }
  }

  @override
  void dispose() {
    alive = false;
    unawaited(stop());
    state.removeListener(accountChanged);
    state.connectionProtection.removeListener(protectionChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

class CameraDownloadsPage extends StatefulWidget {
  const CameraDownloadsPage({
    super.key,
    required this.state,
    this.embedded = false,
    this.compact = false,
  });
  final AppState state;
  final bool embedded, compact;
  @override
  State<CameraDownloadsPage> createState() => _CameraDownloadsPageState();
}

class _CameraDownloadsPageState extends State<CameraDownloadsPage> {
  bool loading = true;
  CameraDownloads get queue => widget.state.cameraDownloads;
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    if (mounted) setState(() => loading = true);
    try {
      await queue.restore();
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$failure')));
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> changeQueue() async {
    final expectedOwner = queue.currentOwner;
    try {
      if (queue.busy) {
        await queue.stop();
      } else if (queue.current != null) {
        await queue.resume(queue.current!['id'] as String);
      }
    } catch (failure) {
      if (mounted && expectedOwner == queue.currentOwner) {
        report(context, failure);
      }
    }
  }

  String get destination {
    final target = object(queue.current!['target']);
    return switch (target['kind']) {
      'systemOnly' || 'system' =>
        target['albumTitle'] as String? ??
            systemAlbumLabel(widget.state.core, target['albumPath'] as String?),
      'folder' => target['name'] as String? ?? '所选文件夹',
      _ => '应用相册',
    };
  }

  bool get onlySaving {
    final remaining = queue.items.where(
      (item) => !['completed', 'skipped'].contains(item['phase']),
    );
    return remaining.isNotEmpty &&
        remaining.every((item) => item['receipt'] is Map);
  }

  Widget resultRow(Json item, Map<String, Photo> photos) {
    final kind = object(queue.current!['target'])['kind'];
    final systemOnly = kind == 'systemOnly';
    final original = item['receipt'];
    final photo = original is Map ? photos[original['path']] : null;
    final completed = item['phase'] == 'completed';
    final publication = item['publication'];
    final confirmation = [
      if (!systemOnly) '已进应用相册',
      kind == 'folder' ? '已存文件夹' : '已存手机相册',
      if (destination != '手机相册') destination,
    ].join(' · ');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(item['name'] as String),
      subtitle: publication is Map
          ? SavedPhotoResult(
              core: widget.state.core,
              receipt: object(publication),
              destination: confirmation,
            )
          : Text(
              [
                if (!systemOnly && (completed || photo != null))
                  '已进应用相册'
                else if (original is Map)
                  '原文件已接收'
                else if (item['phase'] == 'skipped')
                  '已跳过'
                else
                  '待接收',
                if (!completed && original is Map) '可继续保存',
                if (photo?.info['hasLocation'] == true) '原片含位置',
              ].join(' · '),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.compact) return fullPage(context);
    return AnimatedBuilder(
      animation: queue,
      builder: (context, _) {
        final p = HuePalette.of(context);
        if (queue.current == null &&
            queue.queues.isEmpty &&
            queue.issues.isEmpty) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 22),
            child: ListView(
              shrinkWrap: true,
              primary: false,
              padding: EdgeInsets.zero,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '下载队列',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭下载队列',
                      onPressed: () => Navigator.maybePop(context),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 16, 8, 12),
                  child: Row(
                    children: [
                      Icon(
                        Icons.downloading_rounded,
                        size: 28,
                        color: p.secondary,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              loading ? '正在读取下载记录' : '暂无下载任务',
                              style: const TextStyle(fontSize: 14),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              loading ? '请稍候。' : '选择相机照片后，即可加入队列。',
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.7,
                                color: p.secondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return SizedBox(
          height: (MediaQuery.sizeOf(context).height * .62)
              .clamp(220, 520)
              .toDouble(),
          child: fullPage(context),
        );
      },
    );
  }

  Widget fullPage(BuildContext context) => Scaffold(
    backgroundColor: widget.embedded ? Colors.transparent : null,
    appBar: HueHeader(
      title: '下载队列',
      back: true,
      actions: [
        IconButton(
          tooltip: '刷新记录',
          onPressed: queue.busy ? null : load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: AnimatedBuilder(
      animation: Listenable.merge([queue, widget.state]),
      builder: (context, _) {
        final photos = {
          for (final photo in widget.state.photos) photo.path: photo,
        };
        return ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: [
            Text(
              '接收后保留原文件，中断可继续未完成的照片。',
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: HuePalette.of(context).secondary,
              ),
            ),
            if (queue.issues.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '有 ${queue.issues.length} 项下载记录无法读取，其他有效任务仍可继续。${queue.issues.first['error'] ?? ''}',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (queue.current != null) ...[
              const SizedBox(height: 16),
              Text('已完成 ${queue.done} / ${queue.items.length}'),
              Text('保存位置  $destination'),
              const SizedBox(height: 10),
              if (queue.busy)
                LinearProgressIndicator(
                  value: queue.total > 0 && queue.phase == 'receiving'
                      ? queue.received / queue.total
                      : null,
                ),
              if (queue.busy) const SizedBox(height: 10),
              if (queue.busy)
                Text(
                  '${queue.phase == 'receiving'
                      ? '接收原文件'
                      : queue.phase == 'stopping'
                      ? '完成当前传输后暂停'
                      : queue.phase == 'checking'
                      ? '核对相机目录'
                      : queue.phase == 'publishing'
                      ? '保存到目标位置'
                      : '校验与保存'} · ${cameraByteCount(queue.received)} / ${cameraByteCount(queue.total)}',
                ),
              if (queue.error != null)
                Text(
                  queue.error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (queue.bindingNeeded)
                OutlinedButton(
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('核对当前相机'),
                        content: const Text(
                          '请确认连接的是原相机和原存储卡。仍将逐张核对稳定描述，名称相同不会代替原照片。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('已核对'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true) {
                      try {
                        await queue.bindCurrent();
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(content: Text('$e')));
                        }
                      }
                    }
                  },
                  child: const Text('核对并绑定当前相机'),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 8),
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 50),
                  ),
                  onPressed: queue.phase == 'stopping'
                      ? null
                      : queue.busy
                      ? changeQueue
                      : queue.current!['phase'] == 'done' ||
                            widget.state.cameraLiveActive ||
                            widget.state.cameraManualTransferActive
                      ? null
                      : changeQueue,
                  child: Text(
                    queue.phase == 'stopping'
                        ? '正在暂停队列'
                        : queue.busy
                        ? '停止队列'
                        : onlySaving
                        ? '继续保存'
                        : '继续未完成项',
                  ),
                ),
              ),
              for (final item in queue.items) resultRow(item, photos),
            ],
            if (queue.queues.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('还没有下载队列。请在相机照片中多选并接收。'),
              ),
            for (final item in queue.queues)
              ListTile(
                title: Text('${item['done']} / ${item['count']} 张'),
                subtitle: Text(item['phase'] == 'done' ? '已完成' : '已保存，可继续'),
                trailing: const Icon(Icons.chevron_right),
                enabled: !queue.busy,
                onTap: () async {
                  final expectedOwner = queue.currentOwner;
                  final expectedGeneration = queue.generation;
                  try {
                    final value = await widget.state.core.call(
                      'downloads.get',
                      {'owner': expectedOwner, 'id': item['id']},
                    );
                    if (!mounted ||
                        !context.mounted ||
                        expectedOwner != queue.currentOwner ||
                        expectedGeneration != queue.generation ||
                        queue.busy) {
                      return;
                    }
                    queue.current = value;
                    queue.error = null;
                    queue.changed();
                  } catch (failure) {
                    if (context.mounted &&
                        expectedOwner == queue.currentOwner) {
                      report(context, failure);
                    }
                  }
                },
              ),
          ],
        );
      },
    ),
  );
}

Future<Json?> chooseDownloadTarget(BuildContext context, AppState state) async {
  final kind = await showDialog<String>(
    context: context,
    builder: (c) => SimpleDialog(
      title: const Text('接收原文件到哪里'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'app'),
          child: const Text('应用相册'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'systemOnly'),
          child: const Text('系统相册'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'system'),
          child: const Text('应用相册 + 系统相册'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(c, 'folder'),
          child: const Text('应用相册 + 选择文件夹'),
        ),
      ],
    ),
  );
  if (kind == null) return null;
  if (kind == 'system' || kind == 'systemOnly') {
    if (!context.mounted) return null;
    final album = await chooseExportAlbum(
      context,
      state.core,
      iosCollections: true,
    );
    if (album == null) return null;
    return {
      'kind': kind,
      'albumPath': ?album.path,
      if (album.collectionId != null) ...{
        'albumId': album.collectionId,
        'albumTitle': album.collectionTitle,
      },
    };
  }
  if (kind == 'folder') {
    final chosen = await OriginalFiles.chooseTarget(
      state.session['user']?['id'] as String? ?? '',
    );
    if (chosen == null) return null;
    return {'kind': kind, ...chosen};
  }
  return {'kind': kind};
}
