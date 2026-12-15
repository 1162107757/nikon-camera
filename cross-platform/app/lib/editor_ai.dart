part of 'editor.dart';

enum _AiPhase { templates, confirm, sending, result, saving, failure }

const _aiOrder = [3, 4, 7, 10, 1, 2, 5, 6, 0, 8, 9, 11, 12, 13, 14, 15, 16];

/// Confine an edit to the originating photo and revision. Suggestions use a
/// read-only renderer until the user commits the entire bundle as one change.
class _EditorAi {
  _EditorAi(this.editor);
  final _EditorPageState editor;
  // A full reset belongs to the original editor's undo stack. Associate the
  // existing working photo with that one checkpoint, never with a recipe file.
  final resetResults = Expando<({Photo photo, String sha})>();
  late final references =
      editor.widget.aiImageBase?.references ?? AiReferenceCache();
  late final recipes = AiRecipeStore.of(editor.widget.state);
  AiTemplateLibrary get library => recipes.library;
  void disposeSession() {
    for (final s in library.shelves.values) {
      s.clearTemporary();
    }
  }

  late final store = AiServiceStore(owner: editor.owner);
  Future<void>? loading;
  bool visible = false, loaded = false, split = true, sending = false;
  AiEditMode mode = AiEditMode.color;
  AiTemplateShelf get shelf => library.shelves[mode]!;
  PortraitAiDraft? _portrait;
  bool _returnToShelf = false;
  bool get portrait => _portrait != null;
  bool get generate => portrait || mode == AiEditMode.image;
  bool get previewingImage => visible && generate && phase == _AiPhase.result;
  _AiPhase phase = _AiPhase.templates;
  bool get locked => visible && phase != _AiPhase.templates;
  bool get current =>
      visible && editor.mounted && editor.sameOwner && !editor.leaving;
  int generation = 0, frame = 0, index = 0;
  List<int> _controls = _aiOrder;
  String status = '', problem = '';
  AiImageRun? _imageRun;
  String? _requestId;
  String? _downloadTaskId;
  bool _fromHistory = false, _picking = false;
  bool _smallerInput = false, _offerSmaller = false;
  int get _inputEdge => _smallerInput
      ? 1280
      : generate
      ? AiEditMode.image.edge
      : mode.edge;
  String? _job, _resultPath;
  String? _originalPath, _originalJob;
  String? get comparisonPath => _originalPath;

  // A local comparison may finish after Back or after a new generation. It
  // must neither interfere with the service job nor publish a stale bitmap.
  Future<void> _loadOriginal() async {
    if (!current || _originalPath != null || _originalJob != null) {
      return;
    }
    final id = _originalJob = 'ai-original-${job()}';
    try {
      final original = await editor.renderOriginalFrame(
        generate ? const {} : editor.recipe.clone().data,
        job: id,
        maxEdge: 1280,
      );
      if (!current || id != _originalJob || effectPath == null) {
        unawaited(editor.discardPreview(original.path, waitForDecode: false));
        return;
      }
      update(() => _originalPath = original.path);
    } catch (_) {
      if (current && id == _originalJob && effectPath != null) {
        update(() => split = false);
        notice('原片暂时无法读取，已保留 AI 效果。');
      }
    } finally {
      if (_originalJob == id) _originalJob = null;
    }
  }

  Size? outputSize;
  AiServiceConfig? _config;
  AiRetouchApi? _api;
  AiRetouchPhoto? _photo;
  bool _exitingToList = false;
  AiPreparedPhoto? _prepared;
  Recipe? _proposal;
  Json? _proposalLocal;
  String _prompt = '';
  String _recipeName = '';
  final _advanced = <String>{};
  String get previewTitle =>
      generate ? 'AI 新图' : ['AI 调色', ..._advanced].join(' · ');
  bool _review = false, _reviewed = false;
  Timer? _debounce;
  bool rendering = false;
  String? get effectPath => locked ? _prepared?.path ?? _resultPath : null;
  void update(VoidCallback fn) {
    if (current) editor.refreshWorkspace(fn);
  }

  void notice(String message) {
    if (editor.mounted && editor.sameOwner) report(editor.context, message);
  }

  void toggleSplit() {
    update(() => split = !split);
    if (split) unawaited(_loadOriginal());
  }

  Widget groupButton(bool enabled) => Expanded(
    flex: 1,
    child: TextButton(
      key: const Key('editor-adjustment-group-ai'),
      onPressed: enabled ? open : null,
      style: TextButton.styleFrom(
        foregroundColor: visible ? _editorYellow : _editorMuted,
        padding: EdgeInsets.zero,
        minimumSize: const Size(44, 44),
        shape: const RoundedRectangleBorder(),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome_outlined, size: 15),
                SizedBox(width: 3),
                Text('AI 修图', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          const SizedBox(height: 5),
          Container(
            width: 22,
            height: 2,
            color: visible ? _editorYellow : Colors.transparent,
          ),
        ],
      ),
    ),
  );

  Future<void> _load() async {
    try {
      await recipes.load();
      if (!editor.mounted || !editor.sameOwner) return;
      for (final s in library.shelves.values) {
        s.editing = true;
      }
      if (editor.widget.initialAiRecipe case final initial?) {
        if (shelf.all.any(
          (r) => r.id == initial.id && r.version == initial.version,
        )) {
          shelf.select(initial);
        } else {
          shelf.chooseForSession(initial);
        }
      }
      unawaited(recipes.refresh());
    } catch (_) {
      notice('本机配方暂时无法读取，仍可使用内置配方。');
    }
    loaded = true;
    update(() {});
  }

  Future<void> open() async {
    if (!editor.toolsEnabled || visible) return;
    editor.refreshWorkspace(() {
      visible = true;
      editor.inlineColorPage = null;
      if (editor.compare) {
        editor.compare = false;
        editor.revision++;
        unawaited(editor.render());
      }
    });
    await (loading ??= _load());
    if (!current) return;
    update(() {});
  }

  // The portrait dock supplies its own instructions. Keep the active recipe
  // and color/image selection intact when opened from the recipe gallery.
  void openPortrait() {
    if (!editor.toolsEnabled || portrait || sending || editor.leaving) return;
    editor.refreshWorkspace(() {
      generation++;
      _returnToShelf = visible;
      _portrait = PortraitAiDraft();
      visible = true;
      editor.inlineColorPage = null;
      if (editor.compare) {
        editor.compare = false;
        editor.revision++;
        unawaited(editor.render());
      }
    });
  }

  Widget portraitDock() => ColoredBox(
    color: const Color(0xff232b26),
    child: Column(
      children: [
        EditorPortraitCategories(
          selected: 5,
          enabled: editor.toolsEnabled,
          inRegion: editor.selectedRegionId?.isNotEmpty == true,
          onSelect: (section) {
            if (section == 5 || !editor.toolsEnabled || !portrait) return;
            close();
            unawaited(editor.openRetouch(section: section));
          },
        ),
        Expanded(child: Builder(builder: build)),
      ],
    ),
  );

  Future<void> saveTemplates() async {
    update(() {});
    try {
      await recipes.persist();
    } catch (_) {
      notice('未能保存配方，请重试。');
    }
  }

  void _clear() {
    generation++;
    frame++;
    _debounce?.cancel();
    _api?.cancel();
    _api = null;
    _imageRun = null;
    _requestId = null;
    _downloadTaskId = null;
    _fromHistory = false;
    _smallerInput = _offerSmaller = false;
    _config = null;
    if (_job case final job?) {
      unawaited(editor.widget.state.core.cancel(job).catchError((_) {}));
    }
    _job = null;
    _photo = null;
    if (_originalJob case final id?) {
      unawaited(editor.widget.state.core.cancel(id).catchError((_) {}));
    }
    _originalJob = null;
    if (_originalPath case final path?) unawaited(editor.discardPreview(path));
    _originalPath = null;
    if (_prepared case final photo?) unawaited(photo.dispose());
    if (_resultPath case final path?) unawaited(editor.discardPreview(path));
    _prepared = null;
    _resultPath = null;
    outputSize = null;
    _proposal = null;
    _proposalLocal = null;
    _prompt = '';
    _recipeName = '';
    _advanced.clear();
    _review = _reviewed = false;
    phase = _AiPhase.templates;
    rendering = false;
    split = true;
    index = 0;
    _controls = _aiOrder;
    sending = false;
    problem = '';
  }

  void close() {
    if (!visible) return;
    _clear();
    _portrait?.dispose();
    _portrait = null;
    _returnToShelf = false;
    visible = false;
  }

  void back() {
    if (!visible || !editor.mounted || phase == _AiPhase.saving) return;
    final submitted = sending;
    if (_review) {
      generation++;
      _api?.cancel();
      _api = null;
      if (_job case final job?) {
        unawaited(editor.widget.state.core.cancel(job).catchError((_) {}));
      }
      _job = null;
      update(() {
        sending = _review = false;
        phase = _AiPhase.result;
        problem = '';
      });
    } else if (!locked && portrait && _returnToShelf) {
      editor.refreshWorkspace(() {
        close();
        visible = true;
      });
    } else {
      editor.refreshWorkspace(locked ? _clear : close);
    }
    if (submitted) notice('已停止等待。服务商可能已经开始处理并计费。');
  }

  Future<void> request(BuildContext context) async {
    if (!current || locked || !editor.toolsEnabled) return;
    if (editor.preview == null ||
        editor.sourceSha.isEmpty ||
        editor.displayedRevision != editor.revision ||
        editor.error != null) {
      notice('请等待当前照片预览完成，再试一次。');
      return;
    }
    final seq = ++generation;
    try {
      final config = await store.load();
      if (!current ||
          generation != seq ||
          !context.mounted ||
          !editor.toolsEnabled) {
        return;
      }
      if (generate ? !config.canGenerate : !config.canColor) {
        await showAiServiceSettings(
          context,
          owner: editor.owner,
          state: editor.widget.state,
        );
        return;
      }
      if (generate) config.checkImageModel();
      final prompt = (_portrait?.prompt ?? shelf.prompt).trim();
      AiTemplateShelf.validatePrompt(prompt);
      update(() {
        _config = config;
        _prompt = prompt;
        if (_portrait case final draft?) {
          _recipeName = draft.title;
        } else {
          final recipe = shelf.selected;
          _recipeName = _prompt == recipe.prompt.trim()
              ? recipe.name
              : '${recipe.name} · 已修改';
        }
        phase = _AiPhase.confirm;
      });
    } on AiServiceException catch (e) {
      notice(e.message);
    } on AppFailure catch (e) {
      notice(e.message);
    } catch (_) {
      notice('无法读取 AI 服务配置。');
    }
  }

  String job() => 'ai-edit-${DateTime.now().microsecondsSinceEpoch}';

  void review() {
    if (phase != _AiPhase.result ||
        _proposal == null ||
        _reviewed ||
        _config == null ||
        rendering ||
        problem.isNotEmpty) {
      return;
    }
    update(() {
      _review = true;
      phase = _AiPhase.confirm;
    });
  }

  String message(Object error) => switch (error) {
    AiServiceException e => e.message,
    AppFailure e => e.message,
    _ => '处理未完成，请检查网络或服务设置。',
  };

  Future<void> findImage() async {
    final config = _config;
    if (!current ||
        _picking ||
        phase != _AiPhase.confirm ||
        !generate ||
        config == null ||
        !config.supportsImageTasks) {
      return;
    }
    final seq = generation;
    _picking = true;
    try {
      final item = await pickAiImageTask(
        editor.context,
        owner: editor.owner,
        state: editor.widget.state,
        config: config,
      );
      if (item == null ||
          !current ||
          generation != seq ||
          phase != _AiPhase.confirm) {
        return;
      }
      await submit(recoverTaskId: item.id);
    } finally {
      _picking = false;
    }
  }

  Future<void> submit({String? recoverTaskId}) async {
    final config = _config;
    if (!current || config == null) return;
    final recovering = recoverTaskId != null;
    if (recovering && (!generate || !config.supportsImageTasks)) return;
    if (phase != _AiPhase.confirm &&
        !(phase == _AiPhase.failure &&
            recovering &&
            _downloadTaskId == recoverTaskId)) {
      return;
    }
    if (_picking && !recovering) return;
    final seq = ++generation, path = editor.widget.photo.path;
    final revision = editor.revision, sha = editor.sourceSha;
    final imageMode = generate;
    final run = imageMode ? AiImageRun(recovering: recovering) : null;
    final taskMode = imageMode && config.supportsImageTasks;
    final chosenEdge = _inputEdge;
    bool reusedReference = false;
    final preparation = Stopwatch()..start();
    int? preparedMs, responseMs;
    int? inputWidth, inputHeight;
    int inputBytes = 0;
    AiServiceException? requestError;
    final elapsed = Stopwatch();
    var imageStage = AiImageStage.submit;
    final owner = editor.owner;
    final prompt = _prompt;
    final reviewing = _review;
    bool valid() =>
        current &&
        seq == generation &&
        editor.widget.photo.path == path &&
        editor.revision == revision &&
        editor.sourceSha == sha;
    update(() {
      if (phase == _AiPhase.confirm) _fromHistory = recovering;
      phase = _AiPhase.sending;
      _imageRun = run;
      _requestId = null;
      _downloadTaskId = null;
      _offerSmaller = false;
      status = recovering ? '正在取回已有图片…' : '正在准备照片…';
    });
    bool issued = false, completed = false;
    try {
      await editor.settleLocalAdjustments();
      if (!valid()) return;
      final frozen = (reviewing ? _proposal! : editor.recipe).clone();
      final currentPhoto = AiRetouchPhoto(
        core: editor.widget.state.core,
        photo: editor.widget.photo,
        owner: owner,
        sourceSha: sha,
        recipe: frozen.data,
        references: imageMode ? references : null,
      );
      var photo = imageMode ? await _imageSource(currentPhoto) : currentPhoto;
      if (!valid()) return;
      if (imageMode && !recovering) {
        photo = await photo.withoutPortraitZones(job: _job = job());
        if (!valid()) return;
      }
      _photo = photo;
      final jpeg = recovering
          ? null
          : await photo.render(
              maxEdge: chosenEdge,
              onReuse: () => reusedReference = true,
              onDimensions: (width, height) {
                inputWidth = width;
                inputHeight = height;
              },
              maxAspectRatio: imageMode && config.provider == AiProvider.aliyun
                  ? 10
                  : null,
              job: _job = job(),
            );
      if (!valid()) return;
      _job = null;
      final saved = await store.load();
      if (!valid()) return;
      if (saved.provider != config.provider ||
          saved.baseUrl != config.baseUrl ||
          saved.apiKey != config.apiKey ||
          saved.imageModel != config.imageModel ||
          saved.colorModel != config.colorModel) {
        throw const AppFailure('服务配置已变更，请重新确认。');
      }
      final api = _api = AiRetouchApi(config);
      update(() {
        status = recovering
            ? '正在取回已有图片…'
            : imageMode
            ? '正在生成新图…'
            : reviewing
            ? '正在复核调色效果…'
            : '正在分析调色参数…';
        sending = !recovering;
      });
      issued = !recovering;
      if (run != null) {
        preparedMs = preparation.elapsedMilliseconds;
        run.waitForModel(submittingTask: taskMode && !recovering);
        late final Uint8List bytes;
        if (recovering) {
          bytes = await api.recoverImage(
            taskId: recoverTaskId,
            onReceive: run.receive,
          );
        } else {
          inputBytes = jpeg!.length;
          elapsed.start();
          bytes = await api.generate(
            jpeg: jpeg,
            prompt: prompt,
            useTask: taskMode,
            onTaskStatus: (status) {
              imageStage = switch (status) {
                'PENDING' => AiImageStage.queued,
                'RUNNING' => AiImageStage.running,
                'SUCCEEDED' => AiImageStage.download,
                _ => imageStage,
              };
              run.taskStatus(status);
            },
            onReceive: (received, total) {
              imageStage = AiImageStage.download;
              run.receive(received, total);
            },
          );
        }
        if (!valid()) return;
        responseMs = elapsed.elapsedMilliseconds;
        imageStage = AiImageStage.verify;
        run.checkImage();
        update(() {
          status = '正在检查新图…';
          sending = false;
        });
        final prepared = await photo.prepare(bytes, job: _job = job());
        if (!valid()) {
          await prepared.dispose();
          return;
        }
        editor.pauseEditorDetails();
        update(() {
          completed = true;
          imageStage = AiImageStage.complete;
          _prepared = prepared;
          phase = _AiPhase.result;
          outputSize = Size(
            prepared.width.toDouble(),
            prepared.height.toDouble(),
          );
        });
        unawaited(_loadOriginal());
      } else {
        final changes = await api.adjust(
          jpeg: jpeg!,
          prompt: prompt,
          review: reviewing,
          hasPreset: (frozen.data['presetId'] ?? '') != '',
        );
        if (!valid()) return;
        completed = true;
        update(() {
          sending = false;
          status = '正在本机处理调色…';
        });
        final result = await renderAiColorPlan(frozen, changes, (
          op,
          payload,
        ) async {
          if (!valid()) throw const AppFailure('调色已取消。');
          final data = await editor.widget.state.core.call(op, {
            'path': path,
            'owner': owner,
            ...payload,
          }, _job = job());
          if (!valid()) throw const AppFailure('调色已取消。');
          return data;
        });
        if (!valid()) return;
        editor.pauseEditorDetails();
        void accept() {
          if (!reviewing) {
            final before = frozen.values, after = result.recipe.values;
            _controls = [
              for (final id in _aiOrder)
                if (before[id] != after[id]) id,
              for (final id in _aiOrder)
                if (before[id] == after[id]) id,
            ];
          }
          _proposal = result.recipe;
          _proposalLocal = result.local ?? _proposalLocal;
          _advanced.addAll([
            if (changes.containsKey('hsl')) 'HSL',
            if (changes.containsKey('curves')) '曲线',
            if (changes.containsKey('palette')) '调色盘',
            if (changes.containsKey('cleanup')) '去灰',
            if (changes.containsKey('strength') &&
                (frozen.data['presetId'] ?? '') != '')
              '滤镜',
            if (changes.containsKey('light')) '补光',
            if (changes.containsKey('regions') && result.local != null) '局部',
          ]);
          _review = false;
          _reviewed = reviewing;
          phase = _AiPhase.result;
        }

        if (reviewing) {
          // Keep the editable first result until the new frame is usable.
          await _render(seq, ++frame, candidate: result.recipe, accept: accept);
        } else {
          update(() {
            accept();
            rendering = true;
          });
          await _render(seq, ++frame);
        }
        if (valid() && phase == _AiPhase.result && result.skipped.isNotEmpty) {
          notice('未能建立${result.skipped.join('、')}选区，已跳过这些区域。');
        }
      }
    } catch (e) {
      if (e is AiServiceException) requestError = e;
      if (valid()) {
        update(() {
          phase = _AiPhase.failure;
          problem = message(e);
          _downloadTaskId = recoverTaskId ?? _api?.completedImageTask;
          if (e is AiServiceException) {
            _requestId = e.requestId;
            _offerSmaller =
                _downloadTaskId == null &&
                e.serverError &&
                imageMode &&
                config.provider == AiProvider.aliyun &&
                !_smallerInput;
          }
          if (_downloadTaskId != null) {
            problem += ' 重新下载只取回原结果，不会再次生成。';
          } else if (issued) {
            problem += ' 未重复提交，费用以服务商账单为准。';
          }
        });
      }
    } finally {
      run?.dispose();
      if (seq == generation) {
        _imageRun = null;
        _api = null;
        sending = false;
        if (!rendering) _job = null;
        if (current && phase == _AiPhase.sending) {
          update(() {
            phase = _AiPhase.failure;
            problem = '原片或编辑状态已变化，请重新确认。';
          });
        }
      }
      if (issued) {
        if (imageMode) {
          unawaited(
            recordAiImageDiagnostic(
              owner: owner,
              provider: config.provider,
              model: config.imageModel,
              maxEdge: chosenEdge,
              width: inputWidth,
              height: inputHeight,
              bytes: inputBytes,
              elapsedMs: elapsed.elapsedMilliseconds,
              preparationMs: preparedMs,
              responseMs: responseMs,
              referenceReused: reusedReference,
              asyncMode: taskMode,
              success: completed,
              stage: imageStage,
              httpStatus: requestError?.httpStatus,
              errorCode: requestError?.errorCode,
              requestId: requestError?.requestId,
            ),
          );
        }
        await recordAiCall(
          owner: owner,
          generated: imageMode,
          success: completed,
        );
      }
    }
  }

  Future<void> _render(
    int seq,
    int token, {
    Recipe? candidate,
    VoidCallback? accept,
  }) async {
    final recipe = (candidate ?? _proposal)?.clone();
    bool valid() => current && generation == seq && frame == token;
    if (recipe == null || !valid()) return;
    final id = _job = job();
    try {
      final result = await editor.widget.state.core.call(
        'media.reviewPreview',
        {
          'path': editor.widget.photo.path,
          'owner': editor.owner,
          'recipe': recipe.data,
          'snapshot': true,
          'expectedSourceSha': editor.sourceSha,
          'maxEdge': 1280,
        },
        id,
      );
      final path = result['path'] as String;
      if (!valid()) {
        unawaited(editor.discardPreview(path, waitForDecode: false));
        return;
      }
      final old = _resultPath;
      update(() {
        accept?.call();
        _resultPath = path;
        rendering = false;
        problem = '';
      });
      unawaited(_loadOriginal());
      if (old != null && old != path) unawaited(editor.discardPreview(old));
    } catch (_) {
      if (valid()) {
        if (candidate != null) {
          throw const AppFailure('复核后的画面无法预览，已保留第一轮调色。');
        }
        update(() {
          rendering = false;
          problem = '本机预览失败，点此重试，不重复调用 AI。';
        });
      }
    } finally {
      if (_job == id) _job = null;
    }
  }

  void renderChange([int? value]) {
    final next = ++frame, seq = generation;
    if (_job case final running?) {
      unawaited(editor.widget.state.core.cancel(running).catchError((_) {}));
    }
    update(() {
      if (value != null) _proposal!.setValue(_controls[index], value);
      problem = '';
      rendering = true;
    });
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 100),
      () => _render(seq, next),
    );
  }

  void apply() {
    final next = _proposal;
    if (next == null ||
        !current ||
        rendering ||
        problem.isNotEmpty ||
        _resultPath == null) {
      return;
    }
    final parameter = _controls[index];
    final group = EditorAdjustmentGroup.values.firstWhere(
      (g) => g.items.contains(parameter),
    );
    final local = _proposalLocal;
    editor.change(() {
      close();
      editor.recipe = next;
      editor.selectRegion(null);
      if (local != null) editor.installLocalState(local);
      editor.parameterIndex = parameter;
      editor.rememberedParameters[group] = parameter;
      editor.adjustmentGroup = group;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!editor.mounted || !editor.adjustmentToolsScroll.hasClients) return;
      final scroll = editor.adjustmentToolsScroll;
      final offset = group.items.indexOf(parameter) * 68.0;
      scroll.jumpTo(math.min(scroll.position.maxScrollExtent, offset));
    });
    notice('已应用 AI 调色，可继续微调或一次撤销。');
  }

  // Only image generation uses the original. Colour analysis and fine-tuning
  // always operate on the editor's current pixels.
  Future<AiRetouchPhoto> _imageSource(AiRetouchPhoto current) async {
    final base = editor.widget.aiImageBase;
    if (base != null) {
      if (base.owner != editor.owner || !await File(base.photo.path).exists()) {
        throw const AppFailure('生成前的原片不可用，请重新打开原片。未发送照片。');
      }
      return base;
    }
    final photo = current.photo;
    if (!AiPhotoSource.linked(photo)) {
      // Older builds only kept the hash-based file name, without a source ID.
      if (current.sourceSha.length == 64 &&
          photo.name == 'AI-${current.sourceSha.substring(0, 10)}.jpg') {
        throw const AppFailure('旧版生成图没有关联原片，请从原片选择新配方。未发送照片。');
      }
      return current;
    }
    final source = AiPhotoSource.resolve(
      photo,
      editor.widget.state,
      current.owner,
    );
    final path = source.original.path;
    await current.core.waitForClosingDraft(path, current.owner);
    if (!await File(path).exists()) {
      throw const AppFailure('生成前的原片不可用，请重新打开原片。未发送照片。');
    }
    final saved = await current.core.call('draft.load', {
      'path': path,
      'owner': current.owner,
    });
    if (saved['sourceSha'] != source.sourceSha) {
      throw const AppFailure('原片已变化，请重新打开原片。未发送照片。');
    }
    return AiRetouchPhoto(
      core: current.core,
      photo: source.original,
      owner: current.owner,
      sourceSha: source.sourceSha,
      references: references,
      recipe: saved['recipe'] == null ? Recipe().data : object(saved['recipe']),
    );
  }

  void resumeReplacement() {
    final page = editor.widget;
    if (page.aiReplacement ||
        page.workbench != null ||
        page.initialAiRecipe != null ||
        AiPhotoSource.linked(page.photo) ||
        editor.revision != 0 ||
        visible) {
      return;
    }
    final result = page.state.activeAiResult(
      page.photo,
      editor.owner,
      sourceSha: editor.sourceSha,
    );
    if (result == null) return;
    _showReplacement(
      result,
      AiRetouchPhoto(
        core: page.state.core,
        photo: page.photo,
        owner: editor.owner,
        sourceSha: editor.sourceSha,
        references: references,
        recipe: editor.recipe.data,
      ),
    );
  }

  void _showReplacement(Photo photo, AiRetouchPhoto base) {
    final page = editor.widget;
    final route = ModalRoute.of(editor.context);
    if (route == null || !route.isCurrent) return;
    final navigator = Navigator.of(editor.context);
    // Retain exactly one source editor for Undo, regardless of how many
    // recipes are tried. Back closes only this pair on the calling navigator.
    final exit =
        page.onAiExit ??
        () {
          if (editor.mounted &&
              navigator.mounted &&
              route.isCurrent &&
              !route.isFirst &&
              page.workbench == null) {
            editor.refreshWorkspace(() => _exitingToList = true);
            navigator.pop();
          }
        };
    final replacement = PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => EditorPage(
        state: page.state,
        photo: photo,
        aiImageBase: base,
        onAiReset:
            page.onAiReset ??
            (page.photo.path != base.photo.path
                ? null
                : (result, sha) async {
                    if (editor.mounted &&
                        editor.sameOwner &&
                        route.isCurrent &&
                        editor.sourceSha == base.sourceSha) {
                      await editor.resetPhoto(
                        removedResult: (photo: result, sha: sha),
                      );
                    }
                  }),
        onAiExit: exit,
        photoList: page.photoList,
        onListPhotoChanged: page.onListPhotoChanged,
      ),
    );
    if (page.aiReplacement) {
      navigator.pushReplacement<void, void>(replacement);
    } else {
      navigator.push<void>(replacement);
    }
  }

  Future<void> replacePhoto() async {
    final prepared = _prepared;
    if (!current || phase != _AiPhase.result || prepared == null) return;
    final seq = generation;
    final sha = editor.sourceSha, revision = editor.revision;
    bool valid() =>
        current &&
        seq == generation &&
        editor.sourceSha == sha &&
        editor.revision == revision;
    update(() {
      status = '正在替换当前照片…';
      phase = _AiPhase.saving;
    });
    try {
      final state = editor.widget.state;
      await editor.saveDraft();
      if (!valid()) throw const AppFailure('原片或编辑状态已变化，请重新确认。');
      final base = _photo!;
      final photo = await base.importReplacement(
        prepared,
        state,
        isCurrent: valid,
      );
      if (!editor.mounted || !valid()) {
        throw const AppFailure('当前照片已变化，请从相册打开新图。');
      }
      update(close);
      _showReplacement(photo, base);
    } catch (e) {
      if (current && seq == generation) {
        _job = null;
        update(() => phase = _AiPhase.result);
        notice(message(e));
      }
    }
  }

  Widget _instructionButton() => TextButton(
    key: const Key('ai-image-instruction'),
    onPressed: () {
      if (!current || _fromHistory || !generate) return;
      showAiImageInstruction(
        editor.context,
        owner: editor.owner,
        state: editor.widget.state,
        recipe: _recipeName,
        prompt: _prompt,
        sent: phase == _AiPhase.result,
      );
    },
    style: TextButton.styleFrom(
      foregroundColor: _editorYellow,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(56, 44),
    ),
    child: const Text('查看指令', style: TextStyle(fontSize: 13)),
  );

  Widget build(BuildContext context) {
    if (phase == _AiPhase.templates) {
      if (_portrait case final draft?) {
        return PortraitAiControls(
          draft: draft,
          enabled: editor.toolsEnabled,
          onGenerate: () => unawaited(request(context)),
        );
      }
      if (!loaded) return const Center(child: CircularProgressIndicator());
      return ListenableBuilder(
        listenable: recipes,
        builder: (_, child) => AiShelfView(
          key: ValueKey(mode),
          shelf: shelf,
          recipes: recipes,
          isCurrent: () => current && editor.toolsEnabled,
          onMode: (m) => update(() => mode = m),
          onChanged: saveTemplates,
          onPreview: () => request(context),
          onPortrait: () {
            if (current) openPortrait();
          },
        ),
      );
    }
    final returnLabel = portrait ? '返回精修' : '返回配方';
    final resultBody = switch (phase) {
      _AiPhase.confirm => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (generate)
            Row(
              children: [
                Expanded(
                  child: Text(
                    _recipeName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
                _instructionButton(),
                if (_config!.supportsImageTasks)
                  TextButton(
                    key: const Key('ai-recover-image'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      foregroundColor: _editorMuted,
                    ),
                    onPressed: findImage,
                    child: const Text('找回出图', style: TextStyle(fontSize: 13)),
                  ),
              ],
            )
          else
            Text(
              '${_review ? "二次分析" : "参数调色"} · ${_config!.colorModel}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
          const SizedBox(height: 4),
          Text(
            _confirmationText(),
            style: const TextStyle(fontSize: 13, color: _editorMuted),
          ),
          const SizedBox(height: 12),
          _actions(
            _review ? '返回调色' : '返回修改',
            _review
                ? '确认二次分析'
                : generate
                ? '确认生成新图'
                : '确认获取参数',
            () => submit(),
          ),
        ],
      ),
      _AiPhase.sending when _imageRun != null => AiImageProgress(
        key: ObjectKey(_imageRun),
        run: _imageRun!,
        onStop: back,
      ),
      _AiPhase.sending || _AiPhase.saving => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 8),
          Text(status),
          if (phase == _AiPhase.sending)
            TextButton(onPressed: back, child: Text(sending ? '停止等待' : '取消')),
        ],
      ),
      _AiPhase.failure => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(problem, style: const TextStyle(fontSize: 13)),
          if (_requestId case final id?)
            Text(
              '请求 ID  $id',
              style: const TextStyle(fontSize: 11, color: _editorMuted),
            ),
          const SizedBox(height: 6),
          if (_downloadTaskId case final id?)
            _actions(returnLabel, '重新下载', () => submit(recoverTaskId: id))
          else if (_offerSmaller)
            _actions(returnLabel, '优化参考图', () {
              if (phase != _AiPhase.failure) return;
              update(() {
                _smallerInput = true;
                phase = _AiPhase.confirm;
                problem = '';
              });
            })
          else
            TextButton(
              onPressed: back,
              child: Text(_review ? '返回第一轮调色' : returnLabel),
            ),
        ],
      ),
      _AiPhase.result when generate => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(child: Text(_fromHistory ? '请核对找回的图片' : '新图预览')),
              if (!_fromHistory) ...[
                const SizedBox(width: 8),
                _instructionButton(),
              ],
            ],
          ),
          const SizedBox(height: 10),
          _actions(returnLabel, '替换当前照片', replacePhoto),
        ],
      ),
      _AiPhase.result => _colorPanel(),
      _ => const SizedBox.shrink(),
    };
    return Padding(
      // The workspace's SafeArea already excludes the system navigation bar.
      // Reserve additional breathing room inside the fixed-height dock.
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: LayoutBuilder(
        builder: (ctx, box) => FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(width: box.maxWidth, child: resultBody),
        ),
      ),
    );
  }

  String _confirmationText() {
    final config = _config!;
    final host = switch (config.provider) {
      AiProvider.aliyun => '百炼',
      AiProvider.openai when generate =>
        'OpenAI（${config.provider.imageModels[config.imageModel] ?? config.host}）',
      _ => config.host,
    };
    if (portrait) {
      final image = _smallerInput ? '优化后的整图预览' : '整张原片的预览图';
      return '将$image和精修要求发给$host，可能计费。';
    }
    if (_review) return '将微调后的预览和指令再次发给$host，可能再次计费。';
    final fromOriginal =
        generate &&
        (editor.widget.aiReplacement ||
            AiPhotoSource.linked(editor.widget.photo));
    final input = _smallerInput
        ? '优化后的参考图'
        : fromOriginal
        ? '原片预览'
        : '照片预览';
    return '将$input和指令发给$host，可能计费。';
  }

  Widget _actions(
    String left,
    String right,
    VoidCallback? accept, {
    Widget? middle,
  }) => Row(
    children: [
      Expanded(
        child: TextButton(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: back,
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(left)),
        ),
      ),
      if (middle != null) Expanded(child: middle),
      const SizedBox(width: 8),
      Expanded(
        flex: 2,
        child: FilledButton(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: accept,
          child: FittedBox(fit: BoxFit.scaleDown, child: Text(right)),
        ),
      ),
    ],
  );

  Widget _colorPanel() {
    final values = _proposal!.values;
    final parameter = _controls[index];
    final control = aiColorControls[parameter];
    final ready = !rendering && problem.isEmpty;
    String readout(int id) {
      final n = values[id];
      final text = id == 1 ? '${(n / 10).toStringAsFixed(1)} EV' : '$n';
      return n > 0 ? '+$text' : text;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 56,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              for (final (i, id) in _controls.indexed)
                SizedBox(
                  width: 76,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      foregroundColor: index == i
                          ? _editorYellow
                          : _editorMuted,
                    ),
                    onPressed: () => update(() => index = i),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            aiColorControls[id].$2,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 12),
                          ),
                          Text(
                            readout(id),
                            style: const TextStyle(fontSize: 17),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (problem.isNotEmpty)
          TextButton(onPressed: renderChange, child: Text(problem))
        else
          Slider(
            key: ValueKey('ai-adjust-$parameter'),
            min: control.$3.toDouble(),
            max: control.$4.toDouble(),
            divisions: control.$4 - control.$3,
            value: values[parameter].toDouble(),
            onChanged: (v) => renderChange(v.round()),
          ),
        _actions(
          '返回配方',
          rendering ? '正在预览…' : '应用并微调',
          ready ? apply : null,
          middle: TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: ready && !_reviewed ? review : null,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_reviewed ? '已复核' : '二次分析'),
            ),
          ),
        ),
      ],
    );
  }
}
