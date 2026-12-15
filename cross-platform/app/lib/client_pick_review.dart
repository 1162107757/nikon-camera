part of 'client_pick_workspace.dart';

extension _ReviewPanels on _ClientPickWorkspaceState {
  Widget _reviewPanel(WorkbenchColors c) {
    final detail = _detail;
    final width = MediaQuery.sizeOf(context).width;
    final pending = _marked(ClientMark.pending).length;
    final columns = _review.length.clamp(1, width < 540 ? 2 : 3);
    final compact = MediaQuery.sizeOf(context).height < 510;
    Widget toggle(Photo p) {
      final picked = _draft.contains(p.starKey);
      return TextButton(
        key: ValueKey('client-review-toggle-${p.path}'),
        style: TextButton.styleFrom(
          backgroundColor: picked ? c.selection : c.film,
          foregroundColor: picked ? c.accent : c.ink,
          shape: const RoundedRectangleBorder(),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: const Size(40, 40),
        ),
        onPressed: () => _change(() {
          if (!_draft.remove(p.starKey)) _draft.add(p.starKey);
        }),
        child: Row(
          children: [
            Expanded(
              child: Text(
                p.info['raw'] == true
                    ? '${clientPhotoLabel(p)} RAW'
                    : clientPhotoLabel(p),
                style: const TextStyle(fontFamily: 'monospace'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(
              picked ? Icons.favorite_rounded : Icons.favorite_border,
              size: 18,
              semanticLabel: picked ? '取消选择' : '选中',
            ),
          ],
        ),
      );
    }

    return Dialog(
      insetPadding: EdgeInsets.all(compact ? 10 : 16),
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: detail != null ? 810 : 650),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                18,
                compact ? 0 : 6,
                8,
                compact ? 0 : 6,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      detail?.name ?? '确认选片',
                      style: TextStyle(
                        color: c.ink,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    onPressed: _back,
                    tooltip: detail == null ? '关闭' : '返回清单',
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.line),
            if (detail != null) ...[
              Expanded(
                child: ColoredBox(
                  color: workbenchMonitor,
                  child: SizedBox.expand(
                    child: InteractiveViewer(
                      maxScale: 5,
                      child: _image(detail),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  TextButton.icon(
                    key: const Key('client-review-back'),
                    onPressed: _back,
                    icon: const Icon(Icons.chevron_left_rounded),
                    label: const Text('返回清单'),
                  ),
                  const Spacer(),
                  SizedBox(width: 120, child: toggle(detail)),
                ],
              ),
            ] else ...[
              if (!compact)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 4),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '点照片放大查看，点爱心可以取消或恢复选择。',
                      style: TextStyle(color: c.muted, fontSize: 13),
                    ),
                  ),
                ),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  itemCount: _review.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    mainAxisExtent: compact
                        ? 120
                        : width < 540
                        ? 138
                        : columns == 3
                        ? 172
                        : 220,
                  ),
                  itemBuilder: (_, i) {
                    final p = _review[i];
                    return ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: GestureDetector(
                              key: ValueKey('client-review-image-${p.path}'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _change(() => _detail = p),
                              child: Opacity(
                                opacity: _draft.contains(p.starKey) ? 1 : .48,
                                child: IgnorePointer(
                                  child: _image(p, small: true),
                                ),
                              ),
                            ),
                          ),
                          toggle(p),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Divider(height: 1, color: c.line),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: compact ? 4 : 12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_reviewError != null)
                      Text(
                        _reviewError!,
                        style: TextStyle(fontSize: 13, color: c.accent),
                      ),
                    if (pending > 0 && !compact)
                      Text(
                        '$pending 张待定照片不计入本次选片',
                        style: TextStyle(fontSize: 13, color: c.muted),
                      ),
                    OverflowBar(
                      alignment: MainAxisAlignment.end,
                      spacing: 10,
                      children: [
                        TextButton(
                          key: const Key('client-continue'),
                          onPressed: () => _commit(confirm: false),
                          child: const Text('继续挑选'),
                        ),
                        FilledButton(
                          key: const Key('client-confirm'),
                          onPressed: _draft.isEmpty
                              ? null
                              : () => _commit(confirm: true),
                          style: FilledButton.styleFrom(
                            backgroundColor: c.ink,
                            foregroundColor: c.surface,
                          ),
                          child: Text('确认 ${_draft.length} 张'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _done(WorkbenchColors c) {
    final confirmed = _saved.confirmed!;
    final photos = _review.where((p) => confirmed.contains(p.starKey)).toList();
    return Dialog(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.all(15),
      child: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.check_circle_outline_rounded,
                color: c.ready,
                size: 38,
              ),
              const SizedBox(height: 10),
              Text(
                '已确认 ${confirmed.length} 张照片',
                style: TextStyle(
                  color: c.ink,
                  fontWeight: FontWeight.w600,
                  fontSize: 20,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '选片已保存在本机，可以把平板交还给摄影师了。',
                textAlign: TextAlign.center,
                style: TextStyle(color: c.muted, fontSize: 13),
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 68,
                child: ListView.separated(
                  shrinkWrap: true,
                  scrollDirection: Axis.horizontal,
                  itemCount: photos.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, i) => SizedBox(
                    width: 102,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: _image(photos[i], small: true),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                alignment: WrapAlignment.center,
                children: [
                  TextButton(onPressed: _back, child: const Text('继续选片')),
                  FilledButton.icon(
                    key: const Key('client-return'),
                    onPressed: _askPin,
                    icon: const Icon(Icons.lock_outline, size: 18),
                    style: FilledButton.styleFrom(
                      backgroundColor: c.ink,
                      foregroundColor: c.surface,
                    ),
                    label: const Text('交还平板'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
