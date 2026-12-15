part of 'retouch_workspace.dart';

enum _PortraitSkinTool { selection, tone }

enum _SkinSelectionView { selection, edge, hidden }

enum _SkinSelectionBrush { add, erase }

enum _SkinTonePick { reference, neck, hand }

class _PortraitSkinBrushPainter extends CustomPainter {
  const _PortraitSkinBrushPainter(
    this.points,
    this.radius, {
    required this.erase,
  });

  final List<Offset> points;
  final double radius;
  final bool erase;

  @override
  void paint(Canvas canvas, Size size) {
    final length = radius * size.shortestSide;
    final anchors = points.map(
      (point) => Offset(point.dx * size.width, point.dy * size.height),
    );
    final path = Path()..addPolygon(anchors.toList(), false);
    final pen = Paint()
      ..color = const Color(0x27ffe6d0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = length * 2
      ..style = PaintingStyle.stroke;
    if (!erase) canvas.drawPath(path, pen);
    pen.color = const Color(0xbdfff7ea);
    pen.strokeWidth = 1;
    canvas.drawCircle(anchors.last, length, pen);
  }

  @override
  bool shouldRepaint(_PortraitSkinBrushPainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.radius != radius ||
      oldDelegate.erase != erase;
}

class _PortraitSkinSession {
  _PortraitSkinSession({
    required this.tool,
    required this.before,
    required this.beforeFrame,
    required this.previousUndo,
    required this.previousRedo,
    required this.previousOverlay,
    required this.sourceFace,
  });

  final _PortraitSkinTool tool;
  final Json before;
  final Json? beforeFrame;
  final List<Json> previousUndo, previousRedo;
  final bool previousOverlay;
  final int sourceFace;
  _SkinSelectionView view = _SkinSelectionView.selection;
  _SkinSelectionBrush? brush;
  double radius = .024;
  _SkinTonePick? pick;
  bool showParts = true;
  Json tone = {
    'amount': 58,
    'targets': ['neck'],
  };
}

extension _PortraitSkinTools on _RetouchWorkspaceState {
  bool get skinToolActive => skinSession != null;
  bool get skinToolDrawing => skinSession?.brush != null;
  bool get skinToolPicking => skinSession?.pick != null;
  bool get skinToolReady =>
      workbenchPortraitIdle && !openingSkinSession && !skinToolPicking;

  String get skinToolTitle =>
      skinSession?.tool == _PortraitSkinTool.tone ? '脸颈手肤色统一' : '皮肤选区与边缘保护';

  Json get skinSourceDimensions => {
    'width': (frame?['width'] as num?)?.round() ?? 0,
    'height': (frame?['height'] as num?)?.round() ?? 0,
  };

  Json skinRequest(String action, Json value) => {
    'action': action,
    'index': skinSession?.sourceFace ?? selected,
    'value': {...skinSourceDimensions, ...value},
  };

  Future<void> openPortraitSkinTool(_PortraitSkinTool tool) async {
    if (!workbenchPortraitIdle ||
        skinToolActive ||
        openingSkinSession ||
        editingRegionId?.isNotEmpty == true) {
      return;
    }
    refreshPortrait(() => openingSkinSession = true);
    try {
      await finishToneSelection();
      if (!workbenchPortraitIdle) return;
      if (tool == _PortraitSkinTool.tone && faces.isEmpty) {
        await perform('media.retouchAnalyze', {
          'mode': 'face',
        }, remember: false);
        if (!workbenchPortraitIdle) return;
        if (faces.isEmpty) {
          refreshPortrait(() => notice = '请先识别或选择照片中的人脸。');
          return;
        }
      }
      final editor = _PortraitSkinSession(
        tool: tool,
        before: data!,
        beforeFrame: frame,
        previousUndo: List.of(undo),
        previousRedo: List.of(redo),
        previousOverlay: showOverlay,
        sourceFace: selected,
      );
      if (tool == _PortraitSkinTool.tone && portrait['toneBalance'] is Map) {
        final stored = object(portrait['toneBalance']);
        if (stored['faceIndex'] == selected) editor.tone = stored;
      }
      refreshPortrait(() {
        skinSession = editor;
        undo.clear();
        redo.clear();
        showOverlay = true;
        manual = healMode = photoSampling = false;
        error = notice = null;
      });
      if (!hasUsableSkin(data)) {
        await perform('media.retouchAnalyze', {
          'mode': 'skin',
        }, remember: false);
      }
      if (!current || !identical(editor, skinSession) || error != null) return;
      if (tool == _PortraitSkinTool.tone) {
        if (faces.length > 1 && chosen['hasBodySkinMask'] != true) {
          await perform('media.retouchAnalyze', {
            'mode': 'faceBody',
            'index': editor.sourceFace,
          }, remember: false);
        }
        if (!current || !identical(editor, skinSession) || error != null) {
          return;
        }
        await submitToneBalance(editor.tone, remember: false);
      }
    } finally {
      if (mounted && current) {
        refreshPortrait(() => openingSkinSession = false);
        unawaited(refreshPortraitOverlay());
      }
    }
  }

  void closePortraitSkinTool({required bool apply}) {
    final editor = skinSession;
    if (editor == null || !current) return;
    if (editor.pick != null && !apply) {
      refreshPortrait(() => editor.pick = null);
      return;
    }
    if (apply && !skinToolReady) return;
    final changed = editor.before['localData'] != data?['localData'];
    clearPortraitOverlay();
    refreshPortrait(() {
      if (!apply && !skinToolReady) retireToolWork();
      skinSession = null;
      showOverlay = editor.previousOverlay;
      undo
        ..clear()
        ..addAll(editor.previousUndo);
      redo.clear();
      if (apply && changed) {
        undo.add(editor.before);
        if (undo.length > 32) undo.removeAt(0);
      } else {
        redo.addAll(editor.previousRedo);
        if (!apply && changed) {
          data = editor.before;
          frame = editor.beforeFrame;
          tonePerFace = object(data!['portrait'])['tonePerFace'] as bool?;
        }
      }
      error = notice = null;
    });
    if (!apply && changed) detailInvalidation.value++;
    unawaited(refreshPortraitOverlay());
  }

  Future<void> submitToneBalance(Json draft, {bool remember = true}) async {
    final editor = skinSession;
    if (editor == null || !current || busy) return;
    await perform(
      'media.retouchChange',
      skinRequest('toneBalance', toneRequestValue(draft)),
      remember: remember,
    );
    if (current && identical(editor, skinSession) && error == null) {
      refreshPortrait(() {
        editor.tone = draft;
        editor.pick = null;
      });
    }
  }

  Json toneRequestValue(Json config) => {
    'amount': config['amount'],
    'targets': config['targets'],
    for (final key in ['referenceRgb', 'neck', 'hand'])
      if (config[key] != null) key: config[key],
    if (config['referenceRgb'] == null) 'useFaceReference': true,
  };

  Set<String> toneTargets(Json draft) =>
      (draft['targets'] as List? ?? []).whereType<String>().toSet();

  Json activeToneDraft(_PortraitSkinSession editor) {
    final applied = object(portrait['toneBalance'] ?? {});
    return applied['faceIndex'] == editor.sourceFace && applied['amount'] is num
        ? {...editor.tone, ...applied}
        : editor.tone;
  }

  void toggleTonePart(_PortraitSkinSession editor, String part) {
    final draft = activeToneDraft(editor);
    final parts = toneTargets(draft);
    if (parts.remove(part)) {
      unawaited(submitToneBalance({...draft, 'targets': parts.toList()}));
      return;
    }
    if (part == 'hand' && draft['hand'] == null) {
      refreshPortrait(() => editor.pick = _SkinTonePick.hand);
      return;
    }
    parts.add(part);
    unawaited(submitToneBalance({...draft, 'targets': parts.toList()}));
  }

  Future<void> pickPortraitSkinPoint(Offset at) async {
    final editor = skinSession;
    final choice = editor?.pick;
    if (editor == null || choice == null || busy || !current) return;
    final draft = activeToneDraft(editor);
    if (choice != _SkinTonePick.reference) {
      final part = choice.name;
      await submitToneBalance({
        ...draft,
        part: [at.dx, at.dy],
        'targets': (toneTargets(draft)..add(part)).toList(),
      });
      return;
    }
    final epoch = operationEpoch;
    refreshPortrait(() {
      busy = true;
      stopped = false;
      error = null;
    });
    int? rgb;
    try {
      rgb = await readPortraitReference(at, data!['localData']);
    } catch (failure) {
      if (operationCurrent(epoch)) refreshPortrait(() => error = '$failure');
    } finally {
      if (operationCurrent(epoch)) refreshPortrait(() => busy = false);
    }
    if (rgb != null &&
        operationCurrent(epoch) &&
        identical(editor, skinSession)) {
      await submitToneBalance({...draft, 'referenceRgb': rgb});
    }
  }

  List<Widget> portraitSkinEntries(bool enabled) => [
    Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        workbenchPortraitAction(
          '皮肤选区',
          enabled
              ? () =>
                    unawaited(openPortraitSkinTool(_PortraitSkinTool.selection))
              : null,
        ),
        workbenchPortraitAction(
          '肤色统一',
          enabled
              ? () => unawaited(openPortraitSkinTool(_PortraitSkinTool.tone))
              : null,
        ),
      ],
    ),
  ];

  bool get canShowBatchPortrait =>
      widget.onBatchPortrait != null &&
      !patchMode &&
      editingRegionId?.isNotEmpty != true;

  bool get canOpenBatchPortrait =>
      canShowBatchPortrait &&
      workbenchPortraitIdle &&
      data?['localData'] is String &&
      faces.isNotEmpty &&
      chosen['enabled'] != false &&
      chosen['hasLandmarks'] == true;

  Future<void> openBatchPortrait() async {
    final batch = widget.onBatchPortrait;
    if (batch == null || !canOpenBatchPortrait) return;
    await finishToneSelection();
    if (!canOpenBatchPortrait) return;
    try {
      await batch(data!['localData'] as String, selected);
    } catch (failure) {
      if (current) refreshPortrait(() => error = '$failure');
    }
  }

  Widget buildPortraitSkinPanel() {
    final editor = skinSession!;
    final enabled = skinToolReady;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: EditorToolBackButton(
                  key: const Key('portrait-skin-tool-back'),
                  title: skinToolTitle,
                  onPressed: current
                      ? () => closePortraitSkinTool(apply: false)
                      : null,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: FilledButton(
                key: const Key('portrait-skin-tool-apply'),
                onPressed: enabled
                    ? () => closePortraitSkinTool(apply: true)
                    : null,
                style: FilledButton.styleFrom(
                  backgroundColor: retouchOriginalAccent,
                  foregroundColor: const Color(0xff202416),
                  minimumSize: const Size(52, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 13),
                ),
                child: const Text('应用'),
              ),
            ),
          ],
        ),
        if (busy || openingSkinSession)
          const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: SingleChildScrollView(
            key: PageStorageKey('portrait-skin-tool-${editor.tool.name}'),
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error case final message?)
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (editor.tool == _PortraitSkinTool.selection)
                  ..._portraitSkinSelectionFields(editor, enabled)
                else
                  ..._portraitToneFields(editor, enabled),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _portraitSkinSelectionFields(
    _PortraitSkinSession editor,
    bool enabled,
  ) {
    final settings = object(portrait['skinSelection'] ?? {});
    final mask = hasUsableSkin(data);
    return [
      workbenchPortraitGroup(
        '预览选区',
        action: workbenchPortraitAction(
          '重置选区',
          enabled && mask
              ? () => unawaited(
                  perform(
                    'media.retouchChange',
                    skinRequest('skinSelection', {'reset': true}),
                  ),
                )
              : null,
        ),
      ),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (choice, label) in [
            (_SkinSelectionView.selection, '选区'),
            (_SkinSelectionView.edge, '边缘'),
            (_SkinSelectionView.hidden, '隐藏'),
          ])
            workbenchPortraitAction(
              label,
              enabled
                  ? () {
                      refreshPortrait(() {
                        editor.view = choice;
                        if (choice == _SkinSelectionView.hidden) {
                          editor.brush = null;
                        }
                      });
                      unawaited(refreshPortraitOverlay());
                    }
                  : null,
              selected: editor.view == choice,
            ),
        ],
      ),
      const SizedBox(height: 5),
      workbenchPortraitGroup(
        '手动修正',
        action: workbenchPortraitAction(
          mask ? '撤销' : '识别皮肤',
          mask
              ? enabled && undo.isNotEmpty
                    ? () => unawaited(history(false))
                    : null
              : enabled
              ? () =>
                    unawaited(perform('media.retouchAnalyze', {'mode': 'skin'}))
              : null,
        ),
      ),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (brush, label) in [
            (_SkinSelectionBrush.add, '补选'),
            (_SkinSelectionBrush.erase, '擦除'),
          ])
            workbenchPortraitAction(
              label,
              enabled && mask
                  ? () {
                      refreshPortrait(() {
                        editor.brush = editor.brush == brush ? null : brush;
                        if (editor.view == _SkinSelectionView.hidden) {
                          editor.view = _SkinSelectionView.selection;
                        }
                      });
                      unawaited(refreshPortraitOverlay());
                    }
                  : null,
              selected: editor.brush == brush,
            ),
        ],
      ),
      if (editor.brush != null) ...[
        RetouchOriginalSlider(
          label: '画笔大小',
          value: editor.radius * 1000,
          min: 6,
          max: 90,
          useWorkbenchTheme: widget.workbench,
          onChanged: enabled
              ? (value) => refreshPortrait(() => editor.radius = value / 1000)
              : null,
        ),
        const Text('单指涂抹 · 双指缩放', style: TextStyle(fontSize: 11)),
      ],
      const SizedBox(height: 5),
      workbenchPortraitGroup('边缘保护'),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (id, label) in [
            ('hairline', '发际线'),
            ('features', '五官'),
            ('outline', '面部轮廓'),
          ])
            workbenchPortraitAction(
              label,
              enabled && mask
                  ? () => unawaited(
                      perform(
                        'media.retouchChange',
                        skinRequest('skinSelection', {
                          id: settings[id] == false,
                        }),
                      ),
                    )
                  : null,
              selected: settings[id] != false,
            ),
        ],
      ),
      for (final (key, label, initial) in [
        ('protection', '保护强度', 58),
        ('feather', '边缘柔和', 26),
      ])
        skinToolSlider(
          key,
          label,
          (settings[key] as num?)?.toDouble() ?? initial.toDouble(),
          enabled && mask,
          (amount) => skinRequest('skinSelection', {key: amount}),
        ),
    ];
  }

  List<Widget> _portraitToneFields(_PortraitSkinSession editor, bool enabled) {
    final draft = activeToneDraft(editor);
    final parts = toneTargets(draft);
    final rgb = draft['referenceRgb'] as int?;
    final swatch = rgb ?? draft['faceRgb'] as int?;
    final picking = editor.pick;
    return [
      workbenchPortraitGroup(
        '参考肤色 · 人脸 ${editor.sourceFace + 1}',
        action: workbenchPortraitAction(
          editor.showParts ? '隐藏部位' : '显示部位',
          enabled
              ? () =>
                    refreshPortrait(() => editor.showParts = !editor.showParts)
              : null,
        ),
      ),
      if (picking != null)
        workbenchPortraitAction(
          switch (picking) {
            _SkinTonePick.reference => '点选照片中的参考肤色 · 取消取色',
            _SkinTonePick.neck => '点选颈部皮肤 · 取消标记',
            _SkinTonePick.hand => '点选手部皮肤 · 取消标记',
          },
          !busy ? () => refreshPortrait(() => editor.pick = null) : null,
          selected: true,
        )
      else
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            workbenchPortraitAction(
              '以面部为准',
              enabled && rgb != null
                  ? () {
                      final next = Map<String, dynamic>.of(draft)
                        ..remove('referenceRgb');
                      next['targets'] = (toneTargets(
                        next,
                      )..remove('face')).toList();
                      unawaited(submitToneBalance(next));
                    }
                  : null,
              selected: rgb == null,
            ),
            workbenchPortraitAction(
              '照片取色',
              enabled
                  ? () => refreshPortrait(
                      () => editor.pick = _SkinTonePick.reference,
                    )
                  : null,
              selected: rgb != null,
            ),
            if (swatch != null)
              SizedBox.square(
                dimension: 18,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color(0xff000000 | swatch),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
          ],
        ),
      const SizedBox(height: 6),
      workbenchPortraitGroup('统一部位'),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final (key, label) in [
            ('face', '面部'),
            ('neck', '颈部'),
            ('hand', '手部'),
          ])
            workbenchPortraitAction(
              key == 'face' && rgb == null ? '面部 · 参考' : label,
              enabled && !(key == 'face' && rgb == null)
                  ? () => toggleTonePart(editor, key)
                  : null,
              selected: parts.contains(key),
            ),
        ],
      ),
      if (picking == null)
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final (pick, label) in [
              (_SkinTonePick.neck, '标记颈部'),
              (_SkinTonePick.hand, '标记手部'),
            ])
              workbenchPortraitAction(
                label,
                enabled
                    ? () => refreshPortrait(() => editor.pick = pick)
                    : null,
              ),
          ],
        ),
      skinToolSlider(
        'tone',
        '统一强度',
        (draft['amount'] as num?)?.toDouble() ?? 58,
        enabled && parts.isNotEmpty,
        (amount) => skinRequest(
          'toneBalance',
          toneRequestValue({...draft, 'amount': amount}),
        ),
      ),
    ];
  }

  Widget skinToolSlider(
    String key,
    String label,
    double value,
    bool enabled,
    Json Function(int) request,
  ) {
    final identity = 'portrait-skin-tool-$key';
    final epoch = operationEpoch;
    final session = skinSession;
    final owner = Object();
    bool valid() => operationCurrent(epoch) && identical(skinSession, session);
    bool ownsGesture() => valid() && identical(scalarOwner, owner);
    return RetouchOriginalSlider(
      key: ValueKey(identity),
      label: label,
      value: value,
      min: 0,
      max: 100,
      useWorkbenchTheme: widget.workbench,
      unavailableReason: originalScalarUnavailableReason,
      onTryChangeStart: (_) =>
          enabled && valid() && beginOriginalScalar(identity, owner: owner),
      onChanged: enabled && canStartOriginalScalar
          ? (value) {
              if (ownsGesture()) {
                updateOriginalScalar(identity, request(value.round()));
              }
            }
          : null,
      onChangeEnd: (value) {
        if (!ownsGesture()) return;
        if (key == 'tone' && session != null && !scalarCancelled) {
          session.tone = {...activeToneDraft(session), 'amount': value.round()};
        }
        endOriginalScalar();
      },
      onChangeCancel: () {
        if (ownsGesture()) endOriginalScalar(cancel: true);
      },
    );
  }

  Widget buildTonePartMarks() {
    final editor = skinSession!;
    final result = object(portrait['toneBalance'] ?? {});
    final points = <(String, Offset)>[];
    for (final (key, label) in [
      ('faceAnchor', '面部'),
      ('neckAnchor', '颈部'),
      ('handAnchor', '手部'),
    ]) {
      final anchor = result[key];
      if (anchor is List &&
          anchor.length == 2 &&
          anchor.every((value) => value is num)) {
        final point = Offset(
          (anchor[0] as num).toDouble(),
          (anchor[1] as num).toDouble(),
        );
        if (point.dx >= 0 && point.dx <= 1 && point.dy >= 0 && point.dy <= 1) {
          points.add((label, point));
        }
      }
    }
    if (points.every((entry) => entry.$1 != '面部') &&
        editor.sourceFace < faces.length) {
      final face = faces[editor.sourceFace];
      if (face['cx'] is num && face['cy'] is num) {
        points.add((
          '面部',
          Offset(
            (face['cx'] as num).toDouble(),
            (face['cy'] as num).toDouble(),
          ),
        ));
      }
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (_, bounds) => Stack(
          children: [
            for (final (label, point) in points)
              Positioned(
                left: (point.dx * bounds.maxWidth - 20)
                    .clamp(0, math.max(0, bounds.maxWidth - 46))
                    .toDouble(),
                top: (point.dy * bounds.maxHeight)
                    .clamp(0, math.max(0, bounds.maxHeight - 24))
                    .toDouble(),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xdb18231e),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 10,
                        color: retouchOriginalText,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
