part of 'retouch_workspace.dart';

extension _WorkbenchPortraitTools on _RetouchWorkspaceState {
  String get workbenchToolsTitle {
    if (patchMode) return '修补';
    if (regionStart != null) return editingRegionName ?? '局部人像';
    return switch (tab) {
      1 => '肤色与肤质',
      2 => '塑形范围',
      _ when faceMode == 1 => manual ? '手动添加人脸' : '人脸选区',
      _ when faceMode == 2 => '点按祛痘',
      _ => '面部工具',
    };
  }

  List<Widget> workbenchToolFields(bool idle) {
    if (patchMode) return _workbenchPatchFields(idle);
    if (regionStart != null) return _workbenchRegionFields(idle);
    return switch (tab) {
      1 => _workbenchSkinTools(idle),
      2 => _workbenchBodyTools(idle),
      _ => _workbenchFaceTools(idle),
    };
  }

  Widget _workbenchToolNote(String message) => Builder(
    builder: (context) {
      final colors = Theme.of(context).colorScheme;
      return Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          message,
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
        ),
      );
    },
  );

  Widget _workbenchToolActions(List<Widget> children) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Wrap(spacing: 5, runSpacing: 3, children: children),
  );

  Widget _workbenchFaces(bool idle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      workbenchPortraitGroup(
        '当前人脸',
        action: Builder(
          builder: (anchor) => workbenchPortraitAction(
            faces.isEmpty ? '识别人脸' : '重新识别',
            idle ? () => unawaited(detectFaces(anchor: anchor)) : null,
          ),
        ),
      ),
      if (faces.isEmpty)
        _workbenchToolNote('暂无选中的人脸。可以自动识别，也可以手动框选。')
      else
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (index, face) in faces.indexed)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: workbenchPortraitAction(
                    '人脸 ${index + 1}${face['enabled'] == false ? ' · 停用' : ''}',
                    idle ? () => unawaited(selectFace(index)) : null,
                    selected: selected == index,
                  ),
                ),
            ],
          ),
        ),
    ],
  );

  void _workbenchFaceMode(int mode) {
    if (!workbenchPortraitIdle) return;
    cancelBrushSizing();
    cancelOriginalPhotoGesture();
    refreshPortrait(() {
      originalGestureLocal = null;
      notice = null;
      faceMode = mode;
      manual = false;
      selectionBrush = 0;
      healMode = mode == 2;
      if (mode != 0) showOverlay = true;
    });
    unawaited(refreshPortraitOverlay());
  }

  List<Widget> _workbenchFaceTools(bool idle) => [
    if (faceMode == 1 && manual) ...[
      _workbenchToolNote('在照片上拖出人脸范围，松手确认。'),
      workbenchPortraitAction(
        '取消手动添加',
        idle ? () => _workbenchFaceMode(1) : null,
      ),
    ] else ...[
      _workbenchToolActions([
        for (final (mode, label) in ['精修参数', '人脸选区', '手动祛痘'].indexed)
          KeyedSubtree(
            key: ValueKey('workbench-portrait-tool-mode-$mode'),
            child: workbenchPortraitAction(
              label,
              idle && mode != faceMode ? () => _workbenchFaceMode(mode) : null,
              selected: faceMode == mode,
            ),
          ),
      ]),
      if (faceMode != 2) _workbenchFaces(idle),
      ...switch (faceMode) {
        1 => _workbenchFaceSelection(idle),
        2 => _workbenchHealTools(idle),
        _ => _workbenchFaceParameters(idle),
      },
      if (regionStart == null && faceMode == 0)
        workbenchPortraitDetails('其他精修工具', _workbenchFaceExtras(idle)),
    ],
  ];

  List<Widget> workbenchInlineFaceTools(bool idle) => [
    ..._workbenchFaceParameters(idle, inline: true),
    _workbenchFaceSection('人脸选区', _workbenchFaceSelection(idle, inline: true)),
    _workbenchFaceSection('手动祛痘', _workbenchHealTools(idle, inline: true)),
    _workbenchFaceSection('其他精修工具', _workbenchFaceExtras(idle, inline: true)),
    Align(
      alignment: AlignmentDirectional.centerEnd,
      child: WorkbenchToolAction(
        icon: Icons.fit_screen_outlined,
        label: '适应照片',
        onPressed: idle ? fitWorkbenchPortraitPhoto : null,
      ),
    ),
  ];

  Widget _workbenchFaceSection(String title, List<Widget> controls) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [workbenchPortraitGroup(title), ...controls],
    ),
  );

  List<Widget> _workbenchFaceExtras(bool idle, {bool inline = false}) => [
    _workbenchToolActions([
      workbenchPortraitAction(
        '自然精修',
        idle
            ? () {
                if (inline) {
                  if (faceMode != 0) _workbenchFaceMode(0);
                  unawaited(originalNatural());
                } else {
                  unawaited(originalSection(1, natural: true));
                }
              }
            : null,
      ),
      if (bodyStart == null)
        workbenchPortraitAction(
          '涂抹局部范围',
          idle ? () => unawaited(paintOriginalPortrait()) : null,
        ),
      if (editingRegionId?.isNotEmpty != true)
        workbenchPortraitAction(
          '修补',
          idle ? () => unawaited(openOriginalPatch()) : null,
        ),
    ]),
    if (inline)
      originalValue(
        '自然精修强度',
        'NATURAL',
        skin,
        action: 'skin',
        permitted: hasUsableSkin(data),
      ),
    _workbenchRetouchReset(idle),
  ];

  List<Widget> _workbenchFaceParameters(bool idle, {bool inline = false}) {
    const appearance = [
      'brightness',
      'warmth',
      'redness',
      'smoothing',
      'texture',
    ];
    const landmarks = [
      'shadows',
      'EYE_DETAIL',
      'EYE_WHITE',
      'TEETH',
      'UNDER_EYE',
    ];
    const needsLandmarks = ['EYE_DETAIL', 'EYE_WHITE', 'TEETH', 'UNDER_EYE'];
    const light = ['light', 'FILL', 'LIGHT_X', 'LIGHT_Y'];
    Widget section(String title, List<Widget> controls) => inline
        ? _workbenchFaceSection(title, controls)
        : workbenchPortraitDetails(title, controls);
    Widget value((String, String, String, double, double, bool) field) =>
        originalValue(
          field.$1,
          field.$2,
          chosen,
          action: 'face',
          min: field.$4,
          max: field.$5,
          fraction: field.$6,
          permitted:
              !needsLandmarks.contains(field.$2) ||
              chosen['hasLandmarks'] == true,
        );

    return [
      section('肤色与细节', [
        for (final field in originalFaceFields)
          if (appearance.contains(field.$2) &&
              (!inline || field.$2 == 'warmth' || field.$2 == 'redness'))
            value(field),
      ]),
      section('眼部与牙齿', [
        if (faces.isNotEmpty && chosen['hasLandmarks'] != true)
          workbenchPortraitAction(
            '分析五官',
            idle
                ? () => unawaited(
                    perform('media.retouchAnalyze', {'mode': 'face'}),
                  )
                : null,
          ),
        for (final field in originalFaceFields)
          if (landmarks.contains(field.$2)) value(field),
      ]),
      section('补光方向', [
        originalLightDirection(workbench: true),
        for (final field in originalFaceFields)
          if (light.contains(field.$2) && (!inline || field.$2 != 'light'))
            value(field),
      ]),
      _workbenchManageFace(idle, inline: inline),
    ];
  }

  List<Widget> _workbenchFaceSelection(bool idle, {bool inline = false}) => [
    _workbenchToolActions([
      for (final (index, label) in ['点选', '补选', '擦除'].indexed)
        workbenchPortraitAction(
          label,
          idle && (index == 0 || faces.isNotEmpty)
              ? () {
                  refreshPortrait(() {
                    faceMode = 1;
                    healMode = false;
                    selectionBrush = index;
                    manual = false;
                    showOverlay = true;
                  });
                  unawaited(refreshPortraitOverlay());
                }
              : null,
          selected: faceMode == 1 && selectionBrush == index && !manual,
        ),
      workbenchPortraitAction(
        '手动添加人脸',
        idle
            ? () => setWorkbenchFaceTool(blemish: false, inline: inline)
            : null,
      ),
    ]),
    if (inline && faceMode == 1 && manual) ...[
      _workbenchToolNote('在照片上拖出人脸范围，松手确认。'),
      workbenchPortraitAction(
        '取消手动添加',
        idle ? () => _workbenchFaceMode(1) : null,
      ),
    ] else if (faceMode == 1) ...[
      _workbenchToolNote(
        selectionBrush == 0 ? '在照片上点按人脸即可切换。' : '在照片上涂抹，松手后更新当前人脸的选区。',
      ),
      if (selectionBrush > 0) originalBrushSlider(),
    ],
    if (!inline) _workbenchManageFace(idle),
  ];

  Widget _workbenchManageFace(bool idle, {bool inline = false}) {
    final controls = [
      if (faces.isEmpty)
        _workbenchToolNote('识别或添加人脸后可管理此选区。')
      else
        _workbenchToolActions([
          workbenchPortraitAction(
            chosen['enabled'] == false ? '启用当前人脸' : '停用当前人脸',
            idle
                ? () => unawaited(
                    change('face', {'enabled': chosen['enabled'] == false}),
                  )
                : null,
          ),
          workbenchPortraitAction(
            '删除此人脸',
            idle ? () => unawaited(change('removeFace', {})) : null,
          ),
        ]),
    ];
    return inline
        ? _workbenchFaceSection('人脸管理', controls)
        : workbenchPortraitDetails('人脸管理', controls);
  }

  List<Widget> _workbenchHealTools(bool idle, {bool inline = false}) => [
    if (!inline || faceMode == 2) ...[
      _workbenchToolNote('在照片上点按小瑕疵。双指缩放后可更精确地定位。'),
      originalBrushSlider(),
    ],
    _workbenchToolActions([
      if (inline)
        workbenchPortraitAction(
          faceMode == 2 ? '退出点按模式' : '开启点按模式',
          !idle
              ? null
              : faceMode == 2
              ? () => _workbenchFaceMode(0)
              : () => setWorkbenchFaceTool(blemish: true, inline: true),
          selected: faceMode == 2,
        ),
      workbenchPortraitAction(
        '自动祛痘',
        idle ? () => unawaited(originalAutoBlemishes()) : null,
      ),
      workbenchPortraitAction(
        '撤回上一处祛痘',
        idle && healingHistory.isNotEmpty
            ? () => _workbenchRemoveHeal(healingHistory.last.index)
            : null,
      ),
    ]),
    KeyedSubtree(
      key: const Key('workbench-portrait-heal-history'),
      child: workbenchPortraitDetails('逐处撤销祛痘', [
        if (healingHistory.isEmpty)
          _workbenchToolNote('暂无祛痘记录。')
        else
          for (final item in healingHistory.reversed)
            workbenchPortraitGroup(
              '第 ${item.index + 1} 处 · ${(item.x * 100).round()}%, ${(item.y * 100).round()}%',
              action: workbenchPortraitAction(
                '撤销',
                idle ? () => _workbenchRemoveHeal(item.index) : null,
              ),
            ),
      ]),
    ),
  ];

  void _workbenchRemoveHeal(int index) => unawaited(
    perform('media.retouchChange', {'action': 'removeHeal', 'index': index}),
  );

  Widget _workbenchRetouchReset(bool idle) => Builder(
    builder: (anchor) => workbenchPortraitAction(
      '重置人像精修',
      idle ? () => unawaited(_confirmWorkbenchRetouchReset(anchor)) : null,
    ),
  );

  Future<void> _confirmWorkbenchRetouchReset(BuildContext anchor) async {
    final localData = data?['localData'];
    final accepted = await confirmRetouchReset(anchor);
    if (accepted && workbenchPortraitIdle && data?['localData'] == localData) {
      await perform('media.retouchChange', {'action': 'clearPortrait'});
    }
  }

  List<Widget> _workbenchSkinTools(bool idle) {
    if (photoSampling) {
      return [
        _workbenchToolNote('在照片上点按一处皮肤，从当前照片取色。'),
        workbenchPortraitAction(
          '取消取色',
          current && !busy
              ? () => refreshPortrait(() => photoSampling = false)
              : null,
        ),
      ];
    }
    final tone = skinParameter == 'tone';
    final enabled = idle && canEditTone;
    return [
      if (editingRegionId?.isNotEmpty != true) ...portraitSkinEntries(idle),
      _workbenchToolActions([
        workbenchPortraitAction(
          '肤色',
          idle && !tone
              ? () => unawaited(selectOriginalSkinTool('tone'))
              : null,
          selected: tone,
        ),
        workbenchPortraitAction(
          '肤质',
          idle && tone
              ? () => unawaited(selectOriginalSkinTool('smoothing'))
              : null,
          selected: !tone,
        ),
      ]),
      if (tone)
        _workbenchToneFields(idle, enabled)
      else ...[
        workbenchPortraitGroup(
          '肤质参数',
          action: workbenchPortraitAction(
            '识别皮肤',
            idle
                ? () => unawaited(
                    perform('media.retouchAnalyze', {'mode': 'skin'}),
                  )
                : null,
          ),
        ),
        for (final (label, key) in [
          ('自然精修', 'NATURAL'),
          ('磨皮', 'smoothing'),
          ('匀肤', 'EVENNESS'),
          ('去油光', 'SHINE'),
          ('纹理保留', 'TEXTURE'),
        ])
          originalValue(
            label,
            key,
            skin,
            action: 'skin',
            permitted: hasUsableSkin(data),
          ),
        _workbenchToolActions([
          workbenchPortraitAction(
            '应用自然精修',
            idle ? () => unawaited(originalNatural()) : null,
          ),
          workbenchPortraitAction(
            '自动祛痘',
            idle ? () => unawaited(originalAutoBlemishes()) : null,
          ),
        ]),
      ],
      if (bodyStart == null)
        workbenchPortraitAction(
          '涂抹局部范围',
          idle ? () => unawaited(paintOriginalPortrait()) : null,
        ),
      workbenchPortraitDetails('人像处理记录', [
        ..._workbenchHealHistoryOnly(idle),
        _workbenchRetouchReset(idle),
      ]),
    ];
  }

  List<Widget> _workbenchHealHistoryOnly(bool idle) => [
    if (healingHistory.isNotEmpty)
      workbenchPortraitAction(
        '撤回上一处祛痘',
        idle ? () => _workbenchRemoveHeal(healingHistory.last.index) : null,
      ),
    for (final item in healingHistory.reversed)
      workbenchPortraitGroup(
        '第 ${item.index + 1} 处祛痘',
        action: workbenchPortraitAction(
          '撤销',
          idle ? () => _workbenchRemoveHeal(item.index) : null,
        ),
      ),
  ];

  Widget _workbenchToneFields(bool idle, bool enabled) {
    final perFace = tonePerFace == true;
    final toneId = editedTone['toneId'] as num? ?? 0;
    final seed = pickerSeed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        workbenchPortraitGroup('肤色范围'),
        _workbenchToolActions([
          for (final (label, personal) in [('全图肤色', false), ('逐人肤色', true)])
            workbenchPortraitAction(
              label,
              idle && personal != perFace
                  ? () => unawaited(_setWorkbenchToneScope(personal))
                  : null,
              selected: personal == perFace,
            ),
          if (!perFace)
            workbenchPortraitAction(
              '重新识别皮肤',
              enabled
                  ? () => unawaited(
                      perform('media.retouchAnalyze', {'mode': 'skin'}),
                    )
                  : null,
            ),
        ]),
        if (perFace) ...[
          _workbenchFaces(idle),
          _workbenchToolActions([
            for (final (label, body) in [('仅脸部', false), ('全身皮肤', true)])
              workbenchPortraitAction(
                label,
                enabled && (chosen['toneBody'] == true) != body
                    ? () => unawaited(originalToneBody(body))
                    : null,
                selected: (chosen['toneBody'] == true) == body,
              ),
          ]),
        ],
        _workbenchToneRail(enabled),
        _workbenchToolActions([
          Builder(
            builder: (anchor) => workbenchPortraitAction(
              '自定义肤色',
              enabled && seed != null
                  ? () => unawaited(customTone(seed, anchor: anchor))
                  : null,
            ),
          ),
          workbenchPortraitAction(
            '从照片取色',
            enabled
                ? () => refreshPortrait(() {
                    notice = null;
                    photoSampling = true;
                    sampleSeed = seed;
                  })
                : null,
          ),
        ]),
        if (toneId != 0)
          originalValue(
            '肤色强度',
            'toneAmount',
            editedTone,
            action: toneAction,
            fraction: true,
            permitted: perFace || hasUsableSkin(data),
          ),
        workbenchPortraitDetails('管理个人色卡', [
          if (toneCards.isEmpty) _workbenchToolNote('在自定义肤色中可保存常用色卡。'),
          for (final card in toneCards)
            workbenchPortraitGroup(
              card.name,
              action: Builder(
                builder: (anchor) => workbenchPortraitAction(
                  '删除',
                  idle
                      ? () => unawaited(deleteToneCard(card, anchor: anchor))
                      : null,
                ),
              ),
            ),
        ]),
      ],
    );
  }

  Future<void> _setWorkbenchToneScope(bool personal) async {
    await finishToneSelection();
    if (!workbenchPortraitIdle) return;
    await perform('media.retouchChange', {
      'action': 'toneScope',
      'index': faces.isEmpty ? -1 : selected,
      'value': {'perFace': personal},
    });
  }

  Widget _workbenchToneRail(bool enabled) {
    final swatches = [
      for (final value in data?['tones'] as List? ?? []) object(value),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          for (final swatch in swatches)
            if (swatch['name'] is String && swatch['color'] is int)
              _WorkbenchToneSwatch(
                name: swatch['name'] as String,
                rgb: swatch['color'] as int,
                selected: editedTone['toneId'] == swatch['id'],
                onTap: enabled
                    ? () => unawaited(previewTone({'toneId': swatch['id']}))
                    : null,
              ),
          for (final card in toneCards)
            _WorkbenchToneSwatch(
              name: card.name,
              rgb: card.rgb,
              selected:
                  editedTone['toneId'] == 10 &&
                  editedTone['toneRgb'] == card.rgb,
              onTap: enabled
                  ? () => unawaited(previewTone({'toneRgb': card.rgb}))
                  : null,
            ),
        ],
      ),
    );
  }

  List<Widget> _workbenchBodyTools(bool idle) => [
    _workbenchToolNote(switch (bodyTool) {
      1 =>
        portrait['singleLeg'] == true
            ? '把范围框贴合一条腿，拖动边角调整。'
            : '把范围框贴合双腿，中线放在两腿之间。',
      2 => '上边对齐大腿根，底边对齐脚底，并为脚下留出空间。',
      _ => '把范围框放在肩部以下，拖动边角调整。',
    }),
    _workbenchToolActions([
      for (final (index, label) in ['瘦身', '瘦腿', '拉长'].indexed)
        workbenchPortraitAction(
          label,
          idle && index != bodyTool
              ? () => refreshPortrait(() {
                  bodyTool = index;
                  showOverlay = true;
                })
              : null,
          selected: bodyTool == index,
        ),
      Builder(
        builder: (anchor) => workbenchPortraitAction(
          '自动定位',
          idle
              ? () => unawaited(originalBodyAnalysis(true, anchor: anchor))
              : null,
        ),
      ),
    ]),
    workbenchPortraitGroup('微调范围'),
    if (area['left'] is num &&
        area['top'] is num &&
        area['right'] is num &&
        area['bottom'] is num)
      for (final (axis, label) in ['左边', '上边', '宽度', '高度'].indexed)
        _workbenchBodyAxis(axis, label),
    if (bodyTool == 1)
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: const Text('单腿模式'),
        value: portrait['singleLeg'] == true,
        onChanged: idle
            ? (value) => unawaited(
                change('body', {'tool': bodyTool, 'singleLeg': value}),
              )
            : null,
      ),
    workbenchPortraitGroup(
      '塑形强度',
      action: Builder(
        builder: (anchor) => workbenchPortraitAction(
          '精确输入',
          idle ? () => unawaited(_workbenchExactBodyStrength(anchor)) : null,
        ),
      ),
    ),
    originalValue('强度', 'amount', area, action: 'body'),
    workbenchPortraitDetails('保护与重置', [
      _workbenchToolActions([
        workbenchPortraitAction(
          '背景保护',
          idle ? () => unawaited(originalBodyProtection()) : null,
          selected: (portrait['protection'] as num? ?? 0) > 0,
        ),
        workbenchPortraitAction('重置当前塑形', idle ? resetOriginalBody : null),
      ]),
    ]),
  ];

  Future<void> _workbenchExactBodyStrength(BuildContext anchor) async {
    final tool = bodyTool;
    final epoch = operationEpoch;
    final value = await showRetouchOriginalInteger(
      anchor,
      title: '${['瘦身', '瘦腿', '拉长'][tool]}强度',
      value: (area['amount'] as num? ?? 0).round(),
    );
    if (value != null &&
        operationCurrent(epoch) &&
        workbenchPortraitIdle &&
        tool == bodyTool) {
      await change('body', {'tool': tool, 'amount': value});
    }
  }

  Widget _workbenchBodyAxis(int axis, String label) {
    final epoch = operationEpoch;
    final identity = 'body-axis-$bodyTool-$axis';
    final owner = Object();
    final areaValues = [
      area['left'] as num,
      area['top'] as num,
      (area['right'] as num) - (area['left'] as num),
      (area['bottom'] as num) - (area['top'] as num),
    ];
    final enabled = canStartOriginalScalar;
    bool ownsGesture() =>
        operationCurrent(epoch) && identical(scalarOwner, owner);
    return RetouchOriginalSlider(
      key: ValueKey('body-box-$axis'),
      useWorkbenchTheme: true,
      unavailableReason: originalScalarUnavailableReason,
      label: label,
      value: (areaValues[axis] * 1000).toDouble().clamp(0, 1000),
      min: 0,
      max: 1000,
      semanticLabel: '塑形范围$label',
      formatValue: (value) => '${(value / 10).round()}%',
      onTryChangeStart: (_) =>
          operationCurrent(epoch) &&
          beginOriginalScalar(identity, owner: owner),
      onChanged: enabled
          ? (value) {
              if (ownsGesture()) {
                updateOriginalScalar(
                  identity,
                  originalBodyAxis(axis, value / 1000),
                );
              }
            }
          : null,
      onChangeEnd: (_) {
        if (ownsGesture()) endOriginalScalar();
      },
      onChangeCancel: () {
        if (ownsGesture()) endOriginalScalar(cancel: true);
      },
    );
  }

  List<Widget> _workbenchPatchFields(bool idle) => [
    _workbenchToolNote('在照片上涂抹需要移除的区域，松手后自动匹配附近纹理。'),
    originalBrushSlider(patch: true),
    workbenchPortraitAction(
      '移除最后一个修补',
      idle && (data?['patchCount'] as int? ?? 0) > 0
          ? () => unawaited(
              perform('media.retouchChange', {
                'action': 'removePatch',
                'index': (data!['patchCount'] as int) - 1,
              }),
            )
          : null,
    ),
  ];

  List<Widget> _workbenchRegionFields(bool idle) => [
    _workbenchToolNote('调整仅作用于当前选区。'),
    _workbenchToolActions([
      for (final (index, label) in ['面部', '肤质'].indexed)
        workbenchPortraitAction(
          label,
          idle && tab != index ? () => unawaited(originalSection(index)) : null,
          selected: tab == index,
        ),
      workbenchPortraitAction(
        '重新涂抹范围',
        idle ? () => unawaited(paintOriginalPortrait()) : null,
      ),
    ]),
    if (tab == 0)
      ..._workbenchFaceTools(idle)
    else ...[
      workbenchPortraitGroup('局部肤质'),
      for (final (label, name, min) in [
        ('提亮', 'brightness', -100.0),
        ('冷暖', 'warmth', -100.0),
        ('红润', 'redness', -100.0),
        ('磨皮', 'smoothing', 0.0),
        ('纹理保留', 'texture', 0.0),
      ])
        originalValue(
          label,
          name,
          object(portrait['regionSkin'] ?? {}),
          action: 'regionSkin',
          min: min,
          permitted: hasUsableSkin(data),
        ),
    ],
  ];
}

class _WorkbenchToneSwatch extends StatelessWidget {
  const _WorkbenchToneSwatch({
    required this.name,
    required this.rgb,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final int rgb;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final shade = Color(0xff000000 | (rgb & 0xffffff));
    final symbol =
        ThemeData.estimateBrightnessForColor(shade) == Brightness.dark
        ? Colors.white
        : Colors.black87;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(
        color: selected ? colors.primary : colors.outlineVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          shape: shape,
          color: selected ? colors.secondaryContainer : colors.surface,
          child: InkWell(
            customBorder: shape,
            onTap: onTap,
            child: SizedBox(
              width: 70,
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Column(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: shade,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: SizedBox(
                        height: 27,
                        width: double.infinity,
                        child: selected
                            ? Icon(Icons.check, size: 15, color: symbol)
                            : null,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: onTap == null
                            ? colors.onSurfaceVariant
                            : colors.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
