part of 'ai_recipe_feed.dart';

/// The picker never calls a model, uploads a file or preselects a recent photo.
Future<Photo?> pickAiRecipePhoto(
  BuildContext context,
  AppState state, {
  bool allowRaw = true,
  String title = '选一张照片',
}) async {
  if (!requireActiveAccess(context, state)) return null;
  final owner = state.signedInOwner;
  final route = MaterialPageRoute<Photo>(
    builder: (_) => _PickPhoto(
      state: state,
      owner: owner,
      allowRaw: allowRaw,
      title: title,
    ),
  );
  final result = await hueRootPage(context, route);
  await route.completed;
  if (!context.mounted ||
      owner != state.signedInOwner ||
      state.session['logoutPending'] == true ||
      !state.core.businessEnabled) {
    return null;
  }
  return result;
}

class _PickPhoto extends StatefulWidget {
  const _PickPhoto({
    required this.state,
    required this.owner,
    required this.allowRaw,
    required this.title,
  });
  final AppState state;
  final String owner, title;
  final bool allowRaw;
  @override
  State<_PickPhoto> createState() => _PickPhotoState();
}

class _PickPhotoState extends State<_PickPhoto> {
  bool importing = false;
  bool get current =>
      mounted &&
      widget.owner == widget.state.signedInOwner &&
      widget.state.session['logoutPending'] != true &&
      widget.state.core.businessEnabled;
  bool supported(Photo photo) =>
      (widget.allowRaw || photo.info['raw'] != true) &&
      photo.info['mediaType'] != 'video';

  void choose(Photo photo) {
    if (!current || !(ModalRoute.isCurrentOf(context) ?? false)) return;
    if (!supported(photo)) {
      report(context, '请选择已导出的普通照片。');
      return;
    }
    Navigator.pop(context, photo);
  }

  Future<void> pickFile() async {
    if (!current || importing) return;
    setState(() => importing = true);
    try {
      final selected = await widget.state.pickPhoto();
      if (selected != null && current) choose(selected);
    } catch (error) {
      if (mounted && current) {
        report(context, error is AppFailure ? error : '未能读取照片，请重新选择。');
      }
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: HueHeader(
      title: widget.title,
      back: true,
      compact: MediaQuery.sizeOf(context).height < 480,
    ),
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) {
          if (!current) return const Center(child: Text('登录或授权状态已改变，请返回重试。'));
          final photos = widget.state.photos.where(supported).toList();
          return Column(
            children: [
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 4,
                ),
                leading: const HueIcon(HueIconKind.file),
                title: const Text('从设备导入照片'),
                subtitle: widget.allowRaw
                    ? null
                    : const Text('请使用已导出的普通照片，不含 RAW 文件。'),
                onTap: importing ? null : pickFile,
                trailing: const HueIcon(HueIconKind.chevron, size: 16),
              ),
              if (importing) const LinearProgressIndicator(),
              Expanded(
                child: photos.isEmpty
                    ? const Center(child: Text('应用相册中暂无可选照片。'))
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 164,
                              crossAxisSpacing: 6,
                              mainAxisSpacing: 6,
                            ),
                        itemCount: photos.length,
                        itemBuilder: (context, i) {
                          final photo = photos[i];
                          return Semantics(
                            label: photo.name,
                            button: true,
                            child: InkWell(
                              key: ValueKey('ai-photo-${photo.path}'),
                              onTap: importing ? null : () => choose(photo),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    albumSelectionThumbnail(widget.state.core, {
                                      ...photo.info,
                                      'id': photo.path,
                                    }, phone: false),
                                    Positioned(
                                      left: 4,
                                      bottom: 4,
                                      right: 4,
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: _Badge(photo.name),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> _tryPhoto(
  BuildContext context,
  AppState state,
  AiEditTemplate recipe, {
  bool Function()? stillAvailable,
}) async {
  final owner = state.signedInOwner;
  final selected = await pickAiRecipePhoto(context, state);
  if (selected == null ||
      !context.mounted ||
      ModalRoute.isCurrentOf(context) == false) {
    return;
  }
  if (stillAvailable?.call() == false) {
    report(context, '配方已更新或下架，请重新选择。');
    return;
  }
  // Keep the chosen recipe in this route only, including the RAW handoff.
  // Never serialize prompts into URLs or application-wide navigation state.
  var photo = selected;
  EditingViewportState? viewport;
  await hueRootPage<void>(
    context,
    MaterialPageRoute(
      builder: (_) => StatefulBuilder(
        builder: (editor, update) {
          bool current() =>
              editor.mounted &&
              owner == state.signedInOwner &&
              state.session['logoutPending'] != true &&
              state.core.businessEnabled;
          if (!current()) {
            return const Scaffold(
              appBar: HueHeader(title: '修图', back: true),
              body: Center(child: Text('登录或授权状态已改变，请返回重试。')),
            );
          }
          return photo.info['raw'] == true
              ? RawDevelopPage(
                  state: state,
                  photo: photo,
                  automaticallyEdit: true,
                  isCurrent: current,
                  onDeveloped: (working, handoff) {
                    if (current()) {
                      update(() {
                        photo = working;
                        viewport = handoff;
                      });
                    }
                  },
                )
              : EditorPage(
                  state: state,
                  photo: photo,
                  viewportState: viewport,
                  initialAiRecipe: recipe,
                );
        },
      ),
    ),
  );
}
