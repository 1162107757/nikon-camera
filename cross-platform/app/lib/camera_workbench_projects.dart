import 'dart:async';

import 'package:flutter/material.dart';

import 'camera_photo_sort.dart';
import 'domain.dart';
import 'photo_grid.dart';
import 'theme.dart';

class CameraWorkbenchProjectsPage extends StatefulWidget {
  const CameraWorkbenchProjectsPage({
    super.key,
    required this.state,
    required this.onOpen,
  });

  final AppState state;
  final Future<void> Function(String projectId, String projectName) onOpen;

  @override
  State<CameraWorkbenchProjectsPage> createState() => _ProjectsState();
}

class _ProjectsState extends State<CameraWorkbenchProjectsPage> {
  late final _owner = widget.state.cameraLive.currentOwner;
  List<Json> _projects = [];
  Map<String, Photo> _covers = {};
  bool _invalid = false, _busy = false, _loading = true;
  bool _entering = false;
  String? _error;
  String? _receiving;
  int _readRevision = 0;
  ModalRoute<Json>? _formRoute;

  bool get _current =>
      mounted &&
      !_invalid &&
      widget.state.cameraLive.currentOwner == _owner &&
      widget.state.session['logoutPending'] != true;

  String? get _activeProject {
    final live = widget.state.cameraLive;
    return live.active && live.owner == _owner ? live.projectId : null;
  }

  @override
  void initState() {
    super.initState();
    _receiving = _activeProject;
    widget.state.addListener(_checkAccount);
    widget.state.cameraLive.addListener(_liveChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    widget.state.removeListener(_checkAccount);
    widget.state.cameraLive.removeListener(_liveChanged);
    super.dispose();
  }

  void _checkAccount() {
    if (_invalid || _current) return;
    setState(() {
      _invalid = true;
      _entering = false;
      _projects = [];
      _covers = {};
    });
    final route = _formRoute;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void _liveChanged() {
    if (_current && _receiving != _activeProject) {
      setState(() => _receiving = _activeProject);
    }
  }

  Future<void> _load() async {
    if (!_current) return;
    final revision = ++_readRevision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.state.core.call('project.list', {
        'owner': _owner,
        'workbench': true,
      });
      if (!_current || revision != _readRevision) return;
      final rows = (result['items'] as List).map(object).toList();
      final paths = rows
          .map((row) => row['coverPath'])
          .whereType<String>()
          .toSet();
      setState(() {
        _projects = rows;
        _covers = {
          for (final photo in widget.state.photos)
            if (paths.contains(photo.path)) photo.path: photo,
        };
      });
    } catch (failure) {
      if (_current && revision == _readRevision) {
        setState(() => _error = '读取项目失败，$failure');
      }
    } finally {
      if (_current && revision == _readRevision) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _enter({Json? project}) async {
    if (!_current || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (project == null) {
        project = await showModalBottomSheet<Json>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          enableDrag: false,
          builder: (sheet) {
            _formRoute = ModalRoute.of<Json>(sheet);
            return _CreateProjectForm(
              onCreate: (name) async {
                if (!_current) throw const AppFailure('账号已改变，请重新打开工作台。');
                return widget.state.core.call('project.create', {
                  'owner': _owner,
                  'name': name,
                });
              },
            );
          },
        );
        _formRoute = null;
      }
      if (!mounted ||
          !_current ||
          project == null ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      setState(() => _entering = true);
      await widget.onOpen(project['id'] as String, project['name'] as String);
      if (_current) setState(() => _entering = false);
      if (_current) await _load();
    } catch (failure) {
      if (_current) setState(() => _error = '打开项目失败，$failure');
    } finally {
      if (_current) {
        setState(() {
          _entering = false;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context);
    final text = Theme.of(context).textTheme;
    return PopScope(
      canPop: !_entering,
      child: Scaffold(
        backgroundColor: p.surface,
        appBar: AppBar(
          backgroundColor: p.surface,
          foregroundColor: p.ink,
          centerTitle: false,
          titleSpacing: 0,
          scrolledUnderElevation: 0,
          titleTextStyle: text.titleLarge?.copyWith(
            fontWeight: FontWeight.w500,
          ),
          leading: IconButton(
            key: const Key('workbench-projects-back'),
            tooltip: '返回同步',
            onPressed: _entering ? null : () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          title: const Text('联机工作台'),
        ),
        body: SafeArea(
          top: false,
          child: !_current
              ? const Center(child: Text('账号已改变，请重新打开工作台。'))
              : Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 660),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 22, 20, 28),
                      children: [
                        Text(
                          '选择拍摄项目',
                          style: text.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                            color: p.ink,
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (_entering)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 12),
                            child: Text('正在打开项目…'),
                          ),
                        FilledButton.icon(
                          key: const Key('workbench-create-project'),
                          onPressed: _busy ? null : () => _enter(),
                          icon: const Icon(Icons.add, size: 19),
                          label: const Text(
                            '新建项目',
                            style: TextStyle(fontWeight: FontWeight.w400),
                          ),
                          style: FilledButton.styleFrom(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        Text(
                          '历史项目',
                          style: text.titleSmall?.copyWith(
                            color: p.secondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (_error != null)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(_error!),
                            trailing: TextButton(
                              onPressed: _busy ? null : _load,
                              child: const Text('重试'),
                            ),
                          ),
                        if (_loading && _projects.isEmpty)
                          const Center(
                            child: Padding(
                              padding: EdgeInsets.all(28),
                              child: CircularProgressIndicator(),
                            ),
                          ),
                        if (_projects.isEmpty && !_loading && _error == null)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            child: Text(
                              '暂无拍摄项目',
                              style: text.bodyMedium?.copyWith(
                                color: p.secondary,
                              ),
                            ),
                          ),
                        for (final row in _projects) ...[
                          _ProjectTile(
                            core: widget.state.core,
                            project: row,
                            cover: _covers[row['coverPath']],
                            receiving: row['id'] == _receiving,
                            onTap: _busy ? null : () => _enter(project: row),
                          ),
                          const Divider(height: 1),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({
    required this.core,
    required this.project,
    required this.cover,
    required this.receiving,
    required this.onTap,
  });
  final HueviaCore core;
  final Json project;
  final Photo? cover;
  final bool receiving;
  final VoidCallback? onTap;

  String _date(DateTime date) => [
    date.year,
    date.month.toString().padLeft(2, '0'),
    date.day.toString().padLeft(2, '0'),
  ].join('-');

  String? get _dateLabel {
    final capture = cover?.info['capturedAt'];
    if (capture is String) {
      final normalized = capture.replaceFirstMapped(
        RegExp(r'^(\d{4}):(\d{2}):(\d{2}) '),
        (m) => '${m[1]}-${m[2]}-${m[3]}T',
      );
      final time = cameraCaptureTime(normalized);
      if (time != null) return '上次拍摄 ${_date(time)}';
    }
    final received = project['lastReceivedAt'];
    if (received is int && received > 0) {
      return '最近接收 ${_date(DateTime.fromMillisecondsSinceEpoch(received))}';
    }
    final created = project['createdAt'];
    return created is int && created > 0
        ? '创建于 ${_date(DateTime.fromMillisecondsSinceEpoch(created))}'
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final p = HuePalette.of(context), text = Theme.of(context).textTheme;
    final path = project['coverPath'] as String?;
    final date = _dateLabel;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('workbench-project-${project['id']}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: SizedBox.square(
                  dimension: 56,
                  child: ColoredBox(
                    color: p.container,
                    child: path == null || path.isEmpty
                        ? Icon(
                            Icons.photo_library_outlined,
                            color: p.secondary,
                            size: 23,
                          )
                        : albumSelectionThumbnail(core, {
                            'id': path,
                            'raw': project['coverRaw'] == true,
                          }, phone: false),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project['name'] as String,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      ['${project['photoCount'] ?? 0} 张', ?date].join(' · '),
                      style: text.bodySmall?.copyWith(color: p.secondary),
                    ),
                    if (receiving)
                      Text(
                        '接收中',
                        style: text.labelMedium?.copyWith(
                          color: p.ink,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.secondary, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateProjectForm extends StatefulWidget {
  const _CreateProjectForm({required this.onCreate});
  final Future<Json> Function(String) onCreate;
  @override
  State<_CreateProjectForm> createState() => _CreateProjectFormState();
}

class _CreateProjectFormState extends State<_CreateProjectForm> {
  final _name = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty ||
        name.runes.length > 60 ||
        name == '.' ||
        name.contains('..') ||
        RegExp(r'[/\\\p{Cc}\p{Cf}]', unicode: true).hasMatch(name)) {
      setState(
        () => _error = name.isEmpty ? '请输入项目名称' : '名称限 60 个字符，不能包含路径或控制字符',
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = await widget.onCreate(name);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, created);
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '$failure';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24,
            20,
            24,
            20 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '新建项目',
                      style: Theme.of(context).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  IconButton(
                    tooltip: '取消',
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('workbench-project-name'),
                controller: _name,
                autofocus: true,
                enabled: !_saving,
                maxLength: 60,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: '项目名称',
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('workbench-project-submit'),
                onPressed: _saving ? null : _submit,
                child: Text(
                  _saving ? '正在创建…' : '创建并进入',
                  style: const TextStyle(fontWeight: FontWeight.w400),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
