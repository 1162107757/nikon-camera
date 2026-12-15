import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'domain.dart';
import 'print_page_layout.dart';
import 'theme.dart';

const _printChannel = MethodChannel('cc.huevia/photo-print');
Object? _printChannelOwner;

enum _PrintAction { picking, opening }

enum _PrintPaper {
  a4('A4', 210, 297),
  photo5('5 寸相纸', 89, 127),
  photo6('6 寸相纸', 4, 6),
  photo7('7 寸相纸', 5, 7),
  printer('系统纸张', 1, 1);

  const _PrintPaper(this.label, this.width, this.height);
  final String label;
  final double width, height;

  double ratio(bool landscape) => landscape ? height / width : width / height;
}

Future<List<String>> prepareAlbumPrintPhotos(
  List<String> sources, {
  required bool phone,
}) async {
  if (sources.isEmpty) throw const AppFailure('请先选择要打印的照片。');
  final paths = await _printChannel.invokeListMethod<String>('preparePhotos', {
    'sources': sources,
    'phone': phone,
  });
  if (paths == null || paths.length != sources.length) {
    throw const AppFailure('部分所选照片无法读取，请重新选择。');
  }
  return paths;
}

class PhotoPrintPage extends StatefulWidget {
  const PhotoPrintPage({
    super.key,
    this.prepareSelection,
    this.isSelectionCurrent,
  });

  final Future<List<String>> Function(bool Function() isCurrent)?
  prepareSelection;
  final bool Function()? isSelectionCurrent;

  @override
  State<PhotoPrintPage> createState() => _PhotoPrintPageState();
}

class _PhotoPrintPageState extends State<PhotoPrintPage> {
  final _pages = PageController(keepPage: false);
  List<String> _photos = const [];
  _PrintAction? _action;
  String? _error;
  _PrintPaper _paper = _PrintPaper.a4;
  bool _landscape = false;
  bool _fill = false;
  bool _centerOnPaper = true;
  int _page = 0;
  final _requestId = DateTime.now().microsecondsSinceEpoch.toString();
  final Map<int, PrintPageLayout> _layouts = {};
  final Map<int, String> _layoutErrors = {};
  int _layoutRevision = 0, _settingsRevision = 0;
  String? _systemPaperLabel;
  double _systemPaperRatio = 1;
  bool get _android => defaultTargetPlatform == TargetPlatform.android;

  bool get _busy => _action != null;
  bool get _selectionCurrent =>
      mounted && (widget.isSelectionCurrent?.call() ?? true);

  @override
  void initState() {
    super.initState();
    if (_android) {
      _printChannelOwner = this;
      _printChannel.setMethodCallHandler(_onPrintEvent);
      unawaited(_restoreLayout());
    }
    if (widget.prepareSelection != null) unawaited(_loadPhotos());
  }

  @override
  void dispose() {
    if (identical(_printChannelOwner, this)) {
      _printChannelOwner = null;
      _printChannel.setMethodCallHandler(null);
    }
    _pages.dispose();
    super.dispose();
  }

  Future<void> _restoreLayout() async {
    final revision = _settingsRevision;
    try {
      final saved = await _printChannel.invokeMapMethod<Object?, Object?>(
        'lastPrintLayout',
      );
      if (!_selectionCurrent ||
          revision != _settingsRevision ||
          saved == null) {
        return;
      }
      _applySystemLayout(saved);
    } on PlatformException {
      /* Older native hosts retain the requested paper. */
    } on MissingPluginException {
      /* No Android host in isolated UI previews. */
    }
  }

  Future<void> _onPrintEvent(MethodCall call) async {
    if (!_selectionCurrent || call.method != 'printLayoutChanged') return;
    final event = call.arguments;
    if (event is! Map ||
        event['requestId'] != _requestId ||
        event['layout'] is! Map) {
      return;
    }
    _settingsRevision++;
    _applySystemLayout(Map<Object?, Object?>.from(event['layout'] as Map));
  }

  void _applySystemLayout(Map<Object?, Object?> layout) {
    final width = layout['widthMils'], height = layout['heightMils'];
    if (width is! num ||
        height is! num ||
        !width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0 ||
        width > 200000 ||
        height > 200000) {
      return;
    }
    final paper = _PrintPaper.values
        .where((p) => p.name == layout['paper'])
        .firstOrNull;
    if (paper == null) return;
    setState(() {
      _paper = paper;
      _landscape = width > height;
      _systemPaperRatio = width < height ? width / height : height / width;
      _systemPaperLabel = layout['label'] is String
          ? layout['label'] as String
          : '系统纸张';
    });
    _refreshLayouts();
  }

  void _settingsChanged(VoidCallback change) {
    _settingsRevision++;
    setState(change);
    _refreshLayouts();
  }

  void _refreshLayouts() {
    _layoutRevision++;
    _layouts.clear();
    _layoutErrors.clear();
    _loadVisibleLayouts();
  }

  void _loadVisibleLayouts() {
    if (!_android) return;
    for (var i = _page - 1; i <= _page + 1; i++) {
      if (i >= 0 && i < _photos.length && !_layouts.containsKey(i)) {
        unawaited(_loadLayout(i));
      }
    }
  }

  Future<void> _loadLayout(int index) async {
    if (!_selectionCurrent) return;
    final revision = _layoutRevision;
    try {
      final plan = await _printChannel.invokeMapMethod<Object?, Object?>(
        'previewLayout',
        {
          'path': _photos[index],
          'paper': _paper.name,
          'landscape': _landscape,
          'fill': _fill,
          'centerOnPaper': _centerOnPaper,
        },
      );
      if (!_selectionCurrent || revision != _layoutRevision) return;
      if (plan == null) throw const FormatException('Missing print layout');
      final layout = PrintPageLayout.fromMap(plan);
      setState(() {
        _layouts[index] = layout;
        _layoutErrors.remove(index);
      });
    } catch (failure) {
      if (_selectionCurrent && revision == _layoutRevision) {
        setState(
          () => _layoutErrors[index] = _message(failure, '无法准备打印预览，请重试。'),
        );
      }
    }
  }

  void _checkSelection() {
    if (!_selectionCurrent) {
      throw const AppFailure('相册访问状态已变化，请返回重新选片。');
    }
  }

  Future<void> _loadPhotos() async {
    if (_busy) return;
    setState(() {
      _action = _PrintAction.picking;
      _error = null;
    });
    try {
      _checkSelection();
      final prepare = widget.prepareSelection;
      final paths = prepare == null
          ? await _printChannel.invokeListMethod<String>('pickPhotos')
          : await prepare(() => _selectionCurrent);
      if (!mounted || paths == null || paths.isEmpty) return;
      _checkSelection();
      if (_pages.hasClients) _pages.jumpToPage(0);
      setState(() {
        _photos = List.unmodifiable(paths);
        _page = 0;
      });
      _refreshLayouts();
    } catch (failure) {
      if (mounted) {
        setState(() => _error = _message(failure, '无法选取照片，请重试。'));
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _openSystemPrint() async {
    if (_busy || _photos.isEmpty) return;
    setState(() {
      _action = _PrintAction.opening;
      _error = null;
    });
    try {
      _checkSelection();
      final result = await _printChannel.invokeMethod<String>('printPhotos', {
        'paths': _photos,
        'fill': _fill,
        'paper': _paper.name,
        'landscape': _landscape,
        if (_android) 'requestId': _requestId,
        if (_android) 'centerOnPaper': _centerOnPaper,
      });
      if (mounted && result == 'submitted') {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('打印任务已提交，可在系统打印队列查看进度。')));
      }
    } catch (failure) {
      if (mounted) {
        setState(() {
          _error = _message(failure, '无法打开系统打印，请检查打印设置后重试。');
        });
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  String _message(Object failure, String fallback) {
    if (failure is AppFailure) return failure.message;
    final message = failure is PlatformException ? failure.message : null;
    return message != null && message.trim().isNotEmpty ? message : fallback;
  }

  void _movePage(int index) {
    _pages.animateToPage(
      index,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = HuePalette.of(context);
    final selected = _photos.isNotEmpty;
    final fromAlbum = widget.prepareSelection != null;
    return Scaffold(
      appBar: const HueHeader(title: '局域网打印', back: true),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              children: [
                if (selected) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '已选 ${_photos.length} 张照片',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      if (!fromAlbum)
                        TextButton(
                          onPressed: _busy ? null : _loadPhotos,
                          child: const Text('重新选片'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  _paperOptions(),
                  const SizedBox(height: 8),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('完整保留')),
                      ButtonSegment(value: true, label: Text('铺满纸张')),
                    ],
                    selected: {_fill},
                    onSelectionChanged: _busy
                        ? null
                        : (selection) =>
                              _settingsChanged(() => _fill = selection.single),
                  ),
                  const SizedBox(height: 12),
                  if (_android) ...[
                    DropdownButtonFormField<bool>(
                      key: ValueKey(
                        'photo-print-centering-${_centerOnPaper ? 'paper' : 'printable'}',
                      ),
                      initialValue: _centerOnPaper,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: '居中方式',
                        helperMaxLines: 3,
                        helperText: _centerOnPaper
                            ? '完整保留会按较大的边距缩小，让照片在纸张上居中。'
                            : '按打印机允许的区域居中，四周留白可能不对称。',
                      ),
                      items: const [
                        DropdownMenuItem(value: true, child: Text('整张纸居中')),
                        DropdownMenuItem(value: false, child: Text('可打印区域居中')),
                      ],
                      onChanged: _busy
                          ? null
                          : (value) {
                              if (value != null) {
                                _settingsChanged(() => _centerOnPaper = value);
                              }
                            },
                    ),
                    const SizedBox(height: 12),
                  ],
                  _preview(palette),
                  const SizedBox(height: 8),
                  Text(
                    '${_android ? (_layouts[_page]?.marginsKnown == true ? '预览采用上次系统返回的纸张与边距，重新选择打印机后会同步更新。' : '当前为所选纸张的示意预览，打印机边距待系统确认。') : '请在系统面板核对纸张规格。'}${_fill ? '铺满会裁切超出可打印区域的内容。' : '完整保留包含照片边框与底部文字。'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: palette.secondary,
                    ),
                  ),
                ] else
                  Container(
                    decoration: BoxDecoration(
                      color: palette.container,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    padding: const EdgeInsets.fromLTRB(24, 38, 24, 38),
                    child: Column(
                      children: [
                        Icon(
                          Icons.print_outlined,
                          size: 36,
                          color: palette.ink,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          fromAlbum
                              ? (_busy ? '正在准备所选照片…' : '无法准备所选照片')
                              : '选取要打印的照片',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge,
                        ),
                        if (!fromAlbum) ...[
                          const SizedBox(height: 6),
                          Text(
                            '从手机相册选择一张或多张照片，每张打印一页。',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: palette.secondary),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Align(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_error case final message?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ),
                  if (selected)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '找不到打印机时，请确认打印机已开机、与手机在同一局域网，并支持系统打印。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.secondary,
                        ),
                      ),
                    ),
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : selected
                        ? _openSystemPrint
                        : _loadPhotos,
                    child: Text(switch (_action) {
                      _PrintAction.picking => fromAlbum ? '正在准备照片…' : '正在选取照片…',
                      _PrintAction.opening => '系统打印处理中…',
                      null =>
                        selected
                            ? '选择打印机'
                            : fromAlbum
                            ? '重试准备'
                            : '从手机相册选片',
                    }),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _paperOptions() => Row(
    children: [
      Expanded(
        child: DropdownButtonFormField<_PrintPaper>(
          key: ValueKey('photo-print-paper-size-${_paper.name}'),
          initialValue: _paper,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '纸张'),
          items: [
            for (final paper in _PrintPaper.values)
              if (paper != _PrintPaper.printer || _systemPaperLabel != null)
                DropdownMenuItem(
                  value: paper,
                  child: Text(
                    paper == _PrintPaper.printer
                        ? _systemPaperLabel!
                        : paper.label,
                  ),
                ),
          ],
          onChanged: _busy
              ? null
              : (paper) {
                  if (paper != null) _settingsChanged(() => _paper = paper);
                },
        ),
      ),
      const SizedBox(width: 8),
      OutlinedButton.icon(
        key: const Key('photo-print-orientation'),
        onPressed: _busy
            ? null
            : () => _settingsChanged(() => _landscape = !_landscape),
        icon: Icon(
          _landscape
              ? Icons.crop_landscape_outlined
              : Icons.crop_portrait_outlined,
          size: 18,
        ),
        label: Text(_landscape ? '横向' : '竖向'),
      ),
    ],
  );

  Widget _preview(HuePalette palette) => DecoratedBox(
    decoration: BoxDecoration(
      color: palette.container,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      children: [
        SizedBox(
          height: 304,
          child: PageView.builder(
            controller: _pages,
            itemCount: _photos.length,
            onPageChanged: (index) {
              setState(() => _page = index);
              _loadVisibleLayouts();
            },
            itemBuilder: (context, index) => Center(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AspectRatio(
                  key: ValueKey('photo-print-preview-$index'),
                  aspectRatio:
                      _layouts[index]?.paper.aspectRatio ??
                      (_paper == _PrintPaper.printer
                          ? (_landscape
                                ? 1 / _systemPaperRatio
                                : _systemPaperRatio)
                          : _paper.ratio(_landscape)),
                  child: Semantics(
                    label: '第 ${index + 1} 页预览',
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        boxShadow: [
                          BoxShadow(
                            color: Color(0x28000000),
                            offset: Offset(0, 3),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                      child: _pageImage(index),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_photos.length > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: '上一页',
                onPressed: _page == 0 ? null : () => _movePage(_page - 1),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${_page + 1} / ${_photos.length}'),
              IconButton(
                tooltip: '下一页',
                onPressed: _page + 1 >= _photos.length
                    ? null
                    : () => _movePage(_page + 1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
      ],
    ),
  );

  Widget _pageImage(int index) {
    Widget image(BoxFit fit) => Image.file(
      File(_photos[index]),
      fit: fit,
      cacheWidth: 720,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const Center(
        child: Icon(
          Icons.image_not_supported_outlined,
          color: Colors.black54,
          semanticLabel: '这张照片暂时无法预览',
        ),
      ),
    );
    if (!_android) {
      return ClipRect(child: image(_fill ? BoxFit.cover : BoxFit.contain));
    }
    final plan = _layouts[index];
    if (plan == null) {
      return Center(
        child: _layoutErrors.containsKey(index)
            ? Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _layoutErrors[index]!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.black87),
                    ),
                    TextButton(
                      onPressed: () => _loadLayout(index),
                      child: const Text('重试打印预览'),
                    ),
                  ],
                ),
              )
            : const CircularProgressIndicator(semanticsLabel: '正在准备打印预览'),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = constraints.maxWidth / plan.paper.width;
        final area = plan.content, photo = plan.image;
        return Stack(
          children: [
            Positioned.fromRect(
              rect: Rect.fromLTWH(
                area.left * scale,
                area.top * scale,
                area.width * scale,
                area.height * scale,
              ),
              child: ClipRect(
                key: ValueKey('photo-print-content-$index'),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: (photo.left - area.left) * scale,
                      top: (photo.top - area.top) * scale,
                      width: photo.width * scale,
                      height: photo.height * scale,
                      child: image(BoxFit.fill),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
