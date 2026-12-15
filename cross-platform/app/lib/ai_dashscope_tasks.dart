part of 'ai_retouch_api.dart';

// Qwen rotates bucket IDs in addition to the named regional result buckets.
// See https://help.aliyun.com/zh/model-studio/qwen-image-edit-api (OSS FAQ).
// Accept only URLs from a validated task. Never send the API key to OSS.
const _resultBuckets = {
  'dashscope-result-bj.oss-cn-beijing.aliyuncs.com',
  'dashscope-result-hz.oss-cn-hangzhou.aliyuncs.com',
  'dashscope-result-sh.oss-cn-shanghai.aliyuncs.com',
  'dashscope-result-wlcb.oss-cn-wulanchabu.aliyuncs.com',
  'dashscope-result-zjk.oss-cn-zhangjiakou.aliyuncs.com',
  'dashscope-result-sz.oss-cn-shenzhen.aliyuncs.com',
  'dashscope-result-hy.oss-cn-heyuan.aliyuncs.com',
  'dashscope-result-cd.oss-cn-chengdu.aliyuncs.com',
  'dashscope-result-gz.oss-cn-guangzhou.aliyuncs.com',
  'dashscope-result-wlcb-acdr-1.oss-cn-wulanchabu-acdr-1.aliyuncs.com',
};

final _rotatingResult = RegExp(
  r'^dashscope-(?:[a-f0-9]{4}\.oss-(?:accelerate|cn-[a-z]+(?:-[a-z0-9]+)*)'
  r'|result-(?:bj|hz|sh|wlcb|zjk|sz|hy|cd|gz|wlcb-acdr-1)\.oss-accelerate)'
  r'\.aliyuncs\.com$',
);
final _taskIdPattern = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');

bool _trustedResult(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment &&
    uri.path.length > 1 &&
    (_resultBuckets.contains(uri.host) || _rotatingResult.hasMatch(uri.host));

class AiImageTask {
  const AiImageTask(this.id, this.createdAt);
  final String id;
  final DateTime createdAt;
}

extension DashScopeTasks on AiRetouchApi {
  void _checkTaskConfig() {
    _check();
    if (!config.supportsImageTasks) {
      throw const AiServiceException('请先选择支持异步出图的百炼模型。');
    }
  }

  /// The service defaults to a 24-hour window. A key may see other keys'
  /// tasks in the same Alibaba account. Return only selection metadata.
  Future<({List<AiImageTask> items, bool hasMore})> recentImageTasks({
    int page = 1,
  }) async {
    _checkTaskConfig();
    if (page < 1) throw _invalidReply;
    const size = 20;
    final model = config.imageModel.trim();
    final reply = await _get(
      config._base.replace(
        path: '/api/v1/tasks',
        queryParameters: {
          'model_name': model,
          'status': 'SUCCEEDED',
          'page_no': '$page',
          'page_size': '$size',
        },
      ),
    );
    final rows = reply['data'];
    if (rows is! List) throw _invalidReply;
    final seen = <String>{};
    final items = <AiImageTask>[];
    for (final row in rows.whereType<Map>()) {
      if (row['status'] != 'SUCCEEDED' || row['model_name'] != model) continue;
      final id = row['task_id'];
      final time = row['gmt_create'] ?? row['start_time'] ?? row['end_time'];
      if (id is! String ||
          !_taskIdPattern.hasMatch(id) ||
          time is! int ||
          time <= 0 ||
          time > 8640000000000000 ||
          !seen.add(id)) {
        continue;
      }
      items.add(AiImageTask(id, DateTime.fromMillisecondsSinceEpoch(time)));
    }
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final pages = reply['total_page'];
    return (
      items: items,
      hasMore: pages is int ? page < pages : rows.length == size,
    );
  }

  /// A recovery is GET-only, never a fallback to generate().
  Future<Uint8List> recoverImage({
    required String taskId,
    void Function(int, int?)? onReceive,
  }) async {
    _checkTaskConfig();
    if (!_taskIdPattern.hasMatch(taskId)) {
      throw const AiServiceException('百炼任务编号无效。');
    }
    final reply = await _get(
      config._base.replace(path: '/api/v1/tasks/$taskId'),
    );
    if (_abort.isCompleted) throw _cancelled;
    final output = reply['output'];
    if (output is! Map ||
        output['task_id'] != taskId ||
        output['task_status'] != 'SUCCEEDED' ||
        output['code'] != null ||
        reply['code'] != null ||
        (output['model_name'] != null &&
            output['model_name'] != config.imageModel.trim())) {
      throw const AiServiceException('暂时无法取回这张图，请检查任务是否已完成或已过期。');
    }
    return _downloadTaskImage(output, reply['request_id'], onReceive);
  }

  Future<Uint8List> _downloadTaskImage(
    Map output,
    Object? requestId,
    void Function(int, int?)? onReceive,
  ) async {
    final image = _dashScopeResult(output);
    final uri = image.length < 8192 && !image.contains(RegExp(r'[\x00-\x20\\]'))
        ? Uri.tryParse(image)
        : null;
    if (uri == null || !_trustedResult(uri)) {
      final reason = uri == null || uri.path.length <= 1
          ? '图片链接格式异常'
          : uri.scheme != 'https' ||
                uri.port != 443 ||
                uri.userInfo.isNotEmpty ||
                uri.hasFragment
          ? '图片链接未通过安全检查'
          : '图片域名未通过校验';
      throw AiServiceException(
        '百炼已出图，但$reason，已停止下载。',
        requestId: requestId is String && _dashScopeId.hasMatch(requestId)
            ? requestId
            : null,
      );
    }
    return _send(
      http.AbortableRequest('GET', uri, abortTrigger: _abort.future),
      seconds: 60,
      maxBytes: 16 * _mib,
      signedResult: true,
      onReceive: onReceive,
      decode: _checkedImageBytes,
    );
  }

  Future<void> _pollDelay(int seconds) async {
    final ready = Completer<void>();
    final timer = Timer(Duration(seconds: seconds), ready.complete);
    try {
      await Future.any([ready.future, _abort.future]);
      if (_abort.isCompleted) throw _cancelled;
    } finally {
      timer.cancel();
    }
  }

  // Create exactly one task per user confirmation. Neither a network error
  // nor a failed task may initiate another generation.
  Future<Uint8List> _runImageTask(
    Uint8List jpeg,
    String prompt,
    void Function(String)? onTaskStatus,
    void Function(int, int?)? onReceive,
  ) async {
    // Keep one connection pool for creation and status GETs. The signed
    // download still has its own client without authorization headers.
    final client = _injected ?? http.Client();
    final Map<String, dynamic> reply;
    try {
      reply = await _createAndPoll(client, jpeg, prompt, onTaskStatus);
    } finally {
      if (_injected == null) client.close();
    }
    return _downloadTaskImage(
      reply['output'] as Map,
      reply['request_id'],
      onReceive,
    );
  }

  Future<Map<String, dynamic>> _createAndPoll(
    http.Client client,
    Uint8List jpeg,
    String prompt,
    void Function(String)? onTaskStatus,
  ) async {
    final create = _dashScopeImageRequest(
      config,
      jpeg,
      prompt,
      _abort.future,
      task: true,
    );
    var reply = await _send(
      create,
      seconds: 60,
      decode: _decodeJson,
      taskClient: client,
    );
    String? task;
    var waitedSeconds = 0;
    var transientErrors = 0;
    String? lastStatus;
    while (true) {
      if (_abort.isCompleted) throw _cancelled;
      final output = reply['output'];
      final status = output is Map ? output['task_status'] : null;
      if (reply['code'] != null ||
          status == 'FAILED' ||
          (output is Map && output['code'] != null)) {
        throw _dashScopeError({
          'code': (output is Map ? output['code'] : null) ?? reply['code'],
          'request_id': reply['request_id'],
        }, status: 200)!;
      }
      if (output is! Map || status is! String) throw _invalidReply;
      final id = output['task_id'];
      if (id is! String ||
          !_taskIdPattern.hasMatch(id) ||
          task != null && id != task) {
        throw const AiServiceException('百炼返回了无效或不匹配的任务编号，已停止查询。');
      }
      task = id;
      if (status == 'CANCELED') throw const AiServiceException('百炼已取消出图任务。');
      if (status == 'UNKNOWN') {
        throw const AiServiceException('百炼任务不存在或已过期，请核对生成记录。');
      }
      if (!const {'PENDING', 'RUNNING', 'SUCCEEDED'}.contains(status)) {
        throw _invalidReply;
      }
      if (status != lastStatus) {
        onTaskStatus?.call(status);
        lastStatus = status;
      }
      if (_abort.isCompleted) throw _cancelled;
      if (status == 'SUCCEEDED') {
        _completedImageTask = id;
        return reply;
      }
      // The query limit is shared by the account. Only accelerate an active
      // render, then space out long jobs and back off on failed status GETs.
      // https://help.aliyun.com/zh/model-studio/manage-asynchronous-tasks
      final interval = switch (transientErrors) {
        > 0 => 5 * transientErrors,
        _ when waitedSeconds >= 30 => 5,
        _ when status == 'RUNNING' => 2,
        _ => 3,
      };
      await _pollDelay(interval);
      waitedSeconds += interval;
      try {
        reply = await _get(
          config._base.replace(path: '/api/v1/tasks/$task'),
          taskClient: client,
        );
        transientErrors = 0;
      } on AiServiceException catch (e) {
        if (!e.serverError || ++transientErrors > 2) rethrow;
      }
    }
  }
}
