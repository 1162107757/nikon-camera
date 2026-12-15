part of 'ai_retouch_sheets.dart';

Future<AiImageTask?> pickAiImageTask(
  BuildContext context, {
  required String owner,
  required AppState state,
  required AiServiceConfig config,
}) => _present<AiImageTask>(context, _RecoverySheet(owner, state, config));

class _RecoverySheet extends _AccountSheet {
  const _RecoverySheet(String owner, AppState state, this.config)
    : super(owner, state, _createApi);
  final AiServiceConfig config;

  @override
  State<_RecoverySheet> createState() => _RecoveryState();
}

class _RecoveryState extends _AccountSheetState<_RecoverySheet> {
  final _items = <String, AiImageTask>{};
  bool _loading = false, _hasMore = false;
  int _page = 0;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    unawaited(_load(1));
  }

  Future<void> _load(int page) async {
    if (!active || _loading) return;
    setState(() {
      _loading = true;
      _errorText = null;
    });
    try {
      final saved = await AiServiceStore(owner: widget.owner).load();
      if (!active) return;
      final config = widget.config;
      if (saved.provider != config.provider ||
          saved.apiKey != config.apiKey ||
          saved.baseUrl != config.baseUrl ||
          saved.imageModel != config.imageModel) {
        throw const AiServiceException('服务配置已变更，请返回配方重新确认。');
      }
      final api = request = widget.api(saved);
      final result = await api.recentImageTasks(page: page);
      if (!active) return;
      if (page == 1) _items.clear();
      for (final item in result.items) {
        _items[item.id] = item;
      }
      _page = page;
      _hasMore = result.hasMore;
    } catch (e) {
      if (active) {
        _errorText = e is AiServiceException ? e.message : '未能读取百炼任务，请稍后重试。';
      }
    } finally {
      if (active) setState(() => _loading = false);
    }
  }

  Widget _row(AiImageTask item) {
    final time = item.createdAt;
    final suffix = item.id.length > 6
        ? item.id.substring(item.id.length - 6)
        : item.id;
    return ListTile(
      key: ValueKey('ai-recover-task-${item.id}'),
      contentPadding: EdgeInsets.zero,
      title: Text(
        '${_timestamp(time)}:${time.second.toString().padLeft(2, '0')}',
      ),
      subtitle: Text('任务尾号 $suffix', style: _small),
      trailing: const Text('取回预览', style: TextStyle(color: _accent)),
      onTap: () {
        if (active && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, item);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final model =
        config.provider.imageModels[config.imageModel] ?? config.imageModel;
    return _Panel(
      '找回出图',
      [
        Text('$model · 近 24 小时', style: _fieldStyle),
        _notice('按创建时间选择自己的任务。同一阿里云主账号下可能有其他人的记录。只查询和下载，不上传照片或重新生成。'),
        for (final item in _items.values) _row(item),
        if (_loading)
          const LinearProgressIndicator()
        else if (_errorText case final error?) ...[
          _notice(error, error: true),
          TextButton(
            onPressed: () => _load(_page + 1),
            child: const Text('重试查询'),
          ),
        ] else if (_hasMore)
          TextButton(
            onPressed: () => _load(_page + 1),
            child: const Text('加载更多'),
          )
        else if (_items.isEmpty)
          _notice('没有找到已完成的异步任务，请核对生成时使用的模型和账号。'),
      ],
      action: TextButton(
        onPressed: _loading
            ? null
            : () {
                _page = 0;
                _items.clear();
                _load(1);
              },
        child: const Text('刷新'),
      ),
    );
  }
}
