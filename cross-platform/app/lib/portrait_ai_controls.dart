import 'package:flutter/material.dart';

import 'ai_retouch_templates.dart';
import 'domain.dart' show AppFailure;
import 'hue_icons.dart';
import 'retouch_original_controls.dart';

/// A text-only, per-photo draft. The editor owns the actual image and request.
class PortraitAiDraft extends ChangeNotifier {
  static const _base =
      '请直接对整张原片做自然人像精修。自动识别画面中的人物，按实际需要轻微均匀肤色、淡化临时瑕疵、改善眼神和发丝细节。'
      '保留每个人的身份、五官比例、神态、真实肤色、毛孔与皮肤纹理，避免磨皮假白、过度锐化或改变脸型。'
      '保持原有构图、背景、服饰和环境光影，不增添人物、花草、饰品、文字或其他物体。'
      '无法辨认的人物及遮挡区域保持原样。只返回一张完整照片。';
  static const _prefix = '\n补充要求：';
  static final _limit = 500 - _base.length - _prefix.length;

  String _extra = '';
  String get title => '人像 AI 精修';
  String get prompt => _compose(_extra);
  static String _compose(String extra) =>
      extra.isEmpty ? _base : '$_base$_prefix$extra';

  void _setExtra(String value) {
    if (value == _extra) return;
    _extra = value;
    notifyListeners();
  }

  void reset() => _setExtra('');
}

class PortraitAiControls extends StatelessWidget {
  const PortraitAiControls({
    super.key,
    required this.draft,
    required this.onGenerate,
    required this.enabled,
  });

  final PortraitAiDraft draft;
  final VoidCallback onGenerate;
  final bool enabled;

  Future<void> _edit(BuildContext context) async {
    var text = draft._extra;
    final result = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: const Color(0xff23312b),
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (sheet) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Form(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '补充要求（可选）',
                          style: TextStyle(
                            color: retouchOriginalText,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(sheet),
                        color: retouchOriginalAccent,
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  TextFormField(
                    initialValue: text,
                    autofocus: true,
                    minLines: 2,
                    maxLines: 5,
                    maxLength: PortraitAiDraft._limit,
                    style: const TextStyle(color: retouchOriginalText),
                    cursorColor: retouchOriginalAccent,
                    decoration: const InputDecoration(
                      hintText: '例如，只修画面左边的人，保留雀斑',
                      hintStyle: TextStyle(color: retouchOriginalMuted),
                      counterStyle: TextStyle(color: retouchOriginalMuted),
                      errorMaxLines: 2,
                      filled: true,
                      fillColor: Color(0xaa101713),
                      border: OutlineInputBorder(
                        borderSide: BorderSide.none,
                        borderRadius: BorderRadius.all(Radius.circular(10)),
                      ),
                    ),
                    onChanged: (value) => text = value,
                    validator: (value) {
                      try {
                        AiTemplateShelf.validatePrompt(
                          PortraitAiDraft._compose(value?.trim() ?? ''),
                        );
                        return null;
                      } on AppFailure catch (e) {
                        return e.message;
                      }
                    },
                  ),
                  Builder(
                    builder: (form) => FilledButton(
                      style: _primary,
                      onPressed: () {
                        if (Form.of(form).validate()) {
                          Navigator.pop(sheet, text.trim());
                        }
                      },
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (context.mounted && result != null) draft._setExtra(result);
  }

  static final _primary = FilledButton.styleFrom(
    minimumSize: const Size(70, 42),
    padding: const EdgeInsets.symmetric(horizontal: 12),
    backgroundColor: retouchOriginalAccent,
    foregroundColor: const Color(0xff191e17),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.hasBoundedHeight
          ? constraints.maxHeight
          : 156.0;
      final narrow = constraints.maxWidth < 340;
      return SizedBox(
        height: height,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: narrow ? 10 : 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (height >= 96)
                Expanded(
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Image.asset(
                          'assets/ai-recipes/portrait-parts.jpg',
                          width: narrow ? 44 : 56,
                          height: 74,
                          cacheWidth: 180,
                          fit: BoxFit.cover,
                          excludeFromSemantics: true,
                        ),
                      ),
                      SizedBox(width: narrow ? 10 : 14),
                      const Expanded(
                        child: Text(
                          'AI 自动识别并精修整张照片中的人物',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: retouchOriginalText,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              SizedBox(
                height: height.clamp(0.0, 48.0),
                child: Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        key: const Key('portrait-ai-extra'),
                        onPressed: enabled ? () => _edit(context) : null,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          backgroundColor: const Color(0xaa101713),
                          foregroundColor: retouchOriginalText,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          minimumSize: const Size(44, 42),
                        ),
                        child: Row(
                          children: [
                            const HueIcon(HueIconKind.edit, size: 15),
                            const SizedBox(width: 6),
                            Expanded(
                              child: ListenableBuilder(
                                listenable: draft,
                                builder: (_, _) => Text(
                                  draft._extra.isEmpty
                                      ? '补充要求（可选）'
                                      : draft._extra,
                                  style: const TextStyle(fontSize: 12),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: narrow ? 100 : 118,
                      child: FilledButton(
                        key: const Key('portrait-ai-generate'),
                        onPressed: enabled ? onGenerate : null,
                        style: _primary,
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('开始精修', style: TextStyle(fontSize: 13)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: (height - 48).clamp(0.0, 8.0)),
            ],
          ),
        ),
      );
    },
  );
}
