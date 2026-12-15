import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_image_diagnostics.dart';
import 'ai_image_progress.dart';
import 'ai_model_test_image.dart';
import 'ai_retouch_api.dart';
import 'ai_retouch_templates.dart' show AiEditMode;
import 'domain.dart' show AppState;
import 'hue_icons.dart';

part 'ai_image_recovery_sheet.dart';

const _sheet = Color(0xff23322b);
const _accent = Color(0xffffe335);
const _ink = Color(0xfff4f5f7);
const _secondary = Color(0xffc8cdca);
const _error = Color(0xffffb4a7);
const _small = TextStyle(fontSize: 12, color: _secondary, height: 1.5);
String _logKey(String owner) =>
    'huevia.aiRetouch.calls.v1.${sha256.convert(utf8.encode(owner))}';
const _limit = 20;
typedef _ApiFactory = AiRetouchApi Function(AiServiceConfig);

AiRetouchApi _createApi(AiServiceConfig config) => AiRetouchApi(config);

// Keep the provider's account data in memory only. Never derive a remaining
// balance from a count of local requests, or carry it across key changes.
({String id, String value, DateTime at})? _lastQuery;
String _account(String owner, AiServiceConfig c) => sha256
    .convert(
      utf8.encode(
        jsonEncode([
          owner,
          c.provider.name,
          c.baseUrl,
          c.apiKey,
          c.billingMode.name,
          c.billingPath,
          c.billingField,
          c.currency,
        ]),
      ),
    )
    .toString();

String _number(AiServiceConfig config, num n) {
  final value = n.toString().replaceFirst(RegExp(r'\.0$'), '');
  if (config.billingMode == AiBillingMode.usage) return '用量 $value';
  final prefix = config.currency == 'USD' ? r'$' : '¥';
  final fraction = value.split('.');
  final amount = value.contains('e')
      ? value
      : '${fraction.first}.${(fraction.length > 1 ? fraction.last : '').padRight(2, '0')}';
  return '$prefix$amount';
}

String _timestamp(DateTime time) {
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${pad(time.month)}-${pad(time.day)} ${pad(time.hour)}:${pad(time.minute)}';
}

Future<String> aiUsageSummary({required String owner}) async {
  try {
    final config = await AiServiceStore(owner: owner).load();
    if (!config.hasKey) return '接入';
    if (!config.canQuery) return '记录';
    final cached = _lastQuery;
    if (cached != null && cached.id == _account(owner, config)) {
      return cached.value;
    }
    return config.billingMode == AiBillingMode.balance ? '余额' : '用量';
  } catch (_) {
    return '设置';
  }
}

class _Call {
  const _Call(this.time, this.generated, this.success, {this.test = false});
  final DateTime time;
  final bool generated;
  final bool success;
  final bool test;

  String encode() => jsonEncode([
    time.millisecondsSinceEpoch,
    generated,
    success,
    if (test) true,
  ]);

  static Future<List<_Call>> recent(String owner) async {
    final rows =
        await SharedPreferencesAsync().getStringList(_logKey(owner)) ?? [];
    final calls = <_Call>[];
    for (final row in rows.take(_limit)) {
      try {
        if (jsonDecode(row) case [
          int epoch,
          bool image,
          bool ok,
          ...final extra,
        ]) {
          if (extra.isNotEmpty && (extra.length != 1 || extra.first != true)) {
            continue;
          }
          calls.add(
            _Call(
              DateTime.fromMillisecondsSinceEpoch(epoch),
              image,
              ok,
              test: extra.isNotEmpty,
            ),
          );
        }
      } on FormatException {
        continue;
      } on RangeError {
        continue;
      }
    }
    return calls;
  }
}

Future<void>? _logWrites;

/// Record actual edit and test requests. Account queries and local input
/// validation never create entries. Never store prompts or responses.
Future<void> recordAiCall({
  required String owner,
  required bool generated,
  required bool success,
  bool test = false,
}) async {
  final call = _Call(DateTime.now(), generated, success, test: test);
  _lastQuery = null;
  final pending = (_logWrites ?? Future<void>.value()).then((_) async {
    try {
      final entries = await _Call.recent(owner);
      await SharedPreferencesAsync().setStringList(_logKey(owner), [
        call.encode(),
        for (final item in entries.take(_limit - 1)) item.encode(),
      ]);
    } catch (_) {
      // Optional local history is independent of rendering and billing.
    }
  });
  _logWrites = pending;
  await pending;
  if (identical(_logWrites, pending)) _logWrites = null;
}

Future<void> showAiServiceSettings(
  BuildContext context, {
  required String owner,
  AppState? state,
  AiRetouchApi Function(AiServiceConfig)? createApi,
}) => _present(context, _Settings(owner, state, createApi ?? _createApi));

Future<void> showAiUsage(
  BuildContext context, {
  required String owner,
  AppState? state,
  AiRetouchApi Function(AiServiceConfig)? createApi,
}) => _present(context, _Usage(owner, state, createApi ?? _createApi));

/// This snapshot belongs to the current edit only. Never infer instructions
/// from the selected recipe when looking at an older provider task.
Future<void> showAiImageInstruction(
  BuildContext context, {
  required String owner,
  required AppState state,
  required String recipe,
  required String prompt,
  required bool sent,
}) => _present<void>(
  context,
  _InstructionSheet(owner, state, recipe, prompt, sent),
);

class _InstructionSheet extends _AccountSheet {
  const _InstructionSheet(
    String owner,
    AppState state,
    this.recipe,
    this.prompt,
    this.sent,
  ) : super(owner, state, _createApi);
  final String recipe, prompt;
  final bool sent;

  @override
  State<_InstructionSheet> createState() => _InstructionState();
}

class _InstructionState extends _AccountSheetState<_InstructionSheet> {
  @override
  Widget build(BuildContext context) =>
      _Panel(widget.sent ? '本次已发送的指令' : '即将发送的指令', [
        _notice(widget.recipe),
        Text(widget.prompt, style: const TextStyle(fontSize: 15, height: 1.6)),
        if (!widget.sent) _notice('如需调整，收起后点「返回修改」，再编辑生成要求。'),
      ]);
}

abstract class _AccountSheet extends StatefulWidget {
  const _AccountSheet(this.owner, this.session, this.api);
  final String owner;
  final AppState? session;
  final _ApiFactory api;
  bool get sameOwner =>
      session == null ||
      (session!.session['logoutPending'] != true &&
          session!.signedInOwner == owner);
}

// A bottom sheet may outlive its editor. Retire only its own routes, including
// key removal confirmation, without popping unrelated screens or a login page.
abstract class _AccountSheetState<T extends _AccountSheet> extends State<T> {
  bool _expired = false;
  bool get active => mounted && !_expired && widget.sameOwner;
  DialogRoute<bool>? confirmation;
  ModalRoute<dynamic>? _sheetRoute;
  AiRetouchApi? request;

  @override
  void initState() {
    super.initState();
    widget.session?.addListener(_checkOwner);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sheetRoute = ModalRoute.of(context);
    _checkOwner();
  }

  void _checkOwner() {
    if (_expired || widget.sameOwner) return;
    _expired = true;
    request?.cancel();
    _lastQuery = null;
    final routes = [confirmation, _sheetRoute];
    scheduleMicrotask(() {
      for (final route in routes) {
        if (route != null && route.isActive) {
          route.navigator?.removeRoute(route);
        }
      }
    });
  }

  @override
  void dispose() {
    widget.session?.removeListener(_checkOwner);
    request?.cancel();
    super.dispose();
  }
}

Future<T?> _present<T>(BuildContext context, _AccountSheet child) async {
  if (!child.sameOwner) return null;
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    barrierColor: const Color(0x66000000),
    backgroundColor: _sheet,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    clipBehavior: Clip.antiAlias,
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .84,
          ),
          child: Theme(
            data: ThemeData(
              useMaterial3: true,
              colorScheme: const ColorScheme.dark(
                primary: _accent,
                onPrimary: Color(0xff191e17),
                surface: _sheet,
                onSurface: _ink,
                error: _error,
              ),
              textButtonTheme: TextButtonThemeData(
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              filledButtonTheme: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                ),
              ),
            ),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: _ink),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel(this.title, this.children, {this.busy = false, this.action});
  final String title;
  final List<Widget> children;
  final bool busy;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(17, 8, 17, 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ?action,
            IconButton(
              tooltip: '收起',
              onPressed: busy ? null : () => Navigator.pop(context),
              icon: const HueIcon(HueIconKind.close, size: 20, color: _accent),
            ),
          ],
        ),
        ...children,
      ],
    ),
  );
}

Widget _notice(String text, {bool error = false}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 7),
  child: Semantics(
    liveRegion: true,
    child: Text(text, style: error ? _small.copyWith(color: _error) : _small),
  ),
);

const _fieldStyle = TextStyle(fontSize: 14, color: _ink);
const _box = OutlineInputBorder(
  borderRadius: BorderRadius.all(Radius.circular(10)),
  borderSide: BorderSide.none,
);
InputDecoration _decoration(String hint) => InputDecoration(
  filled: true,
  fillColor: const Color(0x28000000),
  hintText: hint,
  hintStyle: const TextStyle(fontSize: 13, color: _secondary),
  hintMaxLines: 2,
  contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
  isDense: true,
  constraints: const BoxConstraints(minHeight: 48),
  border: _box,
  focusedBorder: _box.copyWith(borderSide: const BorderSide(color: _accent)),
);

class _Settings extends _AccountSheet {
  const _Settings(super.owner, super.session, super.api);
  @override
  State<_Settings> createState() => _SettingsState();
}

enum _TestStatus {
  success('成功', HueIconKind.check, Color(0xff97e4b1)),
  stopped('已停止等待', HueIconKind.info, _accent),
  failed('失败', HueIconKind.close, _error);

  const _TestStatus(this.title, this.icon, this.color);
  final String title;
  final HueIconKind icon;
  final Color color;
}

class _ModelFeedback extends StatelessWidget {
  const _ModelFeedback(this.mode, this.status, this.message, {super.key});
  final AiEditMode mode;
  final _TestStatus status;
  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    container: true,
    child: Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: status.color.withValues(alpha: .08),
        border: Border.all(color: status.color.withValues(alpha: .40)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              HueIcon(status.icon, size: 18, color: status.color),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '${mode == AiEditMode.color ? "调色" : "出图"}测试${status.title}',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: status.color,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            message,
            style: const TextStyle(fontSize: 13, height: 1.45, color: _ink),
          ),
        ],
      ),
    ),
  );
}

class _SettingsState extends _AccountSheetState<_Settings> {
  final _base = TextEditingController();
  final _key = TextEditingController();
  final _color = TextEditingController();
  final _image = TextEditingController();
  final _path = TextEditingController();
  final _field = TextEditingController();
  final _status = GlobalKey();
  final _testKeys = {for (final mode in AiEditMode.values) mode: GlobalKey()};
  final _results = <AiEditMode, ({_TestStatus status, String message})>{};
  AiEditMode? _testing;
  AiImageRun? _imageRun;
  final _progressKey = GlobalKey();
  GlobalKey? _lastStatus;
  late Map<AiProvider, AiServiceConfig> _saved;
  late AiProvider _activeProvider;
  AiServiceConfig? _loaded;
  AiProvider get _provider => _loaded!.provider;
  bool get _custom => _provider == AiProvider.custom;
  final _manual = <TextEditingController>{};
  var _mode = AiBillingMode.none;
  String _currency = 'CNY';
  String? _feedback;
  double _keyboardInset = 0;
  bool _errorState = false, _saving = false, _changedAddress = false;
  bool get _keepKey =>
      _loaded?.hasKey == true &&
      !_changedAddress &&
      _base.text.trim() == _loaded!.baseUrl;
  bool get _busy => _saving || request != null || !active;

  Future<void> _usage() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    await _present(
      context,
      _Usage(widget.owner, widget.session, widget.api, fromSettings: true),
    );
  }

  @override
  void initState() {
    super.initState();
    if (active) _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    // A fast response can arrive while the keyboard still covers the sheet.
    if (inset == 0 && _keyboardInset > 0 && _lastStatus != null) {
      _revealStatus(_lastStatus!);
    }
    _keyboardInset = inset;
  }

  @override
  void dispose() {
    for (final c in [_base, _key, _color, _image, _path, _field]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final profiles = await AiServiceStore(owner: widget.owner).loadProfiles();
      if (!active) return;
      _saved = profiles.saved;
      _activeProvider = profiles.active;
      setState(() => _chooseProvider(_activeProvider));
    } catch (_) {
      if (active) setState(() => _feedback = '无法读取本机设置，请重试。');
    }
  }

  void _chooseProvider(AiProvider provider) {
    if (_loaded?.provider == provider) return;
    _results.clear();
    FocusScope.of(context).unfocus();
    final config = _saved[provider] ?? AiServiceConfig.preset(provider);
    _key.clear();
    _changedAddress = false;
    _base.text = config.baseUrl;
    _color.text = config.colorModel;
    _image.text = config.imageModel;
    _manual.clear();
    if (config.colorModel.isNotEmpty &&
        !provider.colorModels.containsKey(config.colorModel)) {
      _manual.add(_color);
    }
    if (config.imageModel.isNotEmpty &&
        !provider.imageModels.containsKey(config.imageModel)) {
      _manual.add(_image);
    }
    _path.text = config.billingPath;
    _field.text = config.billingField;
    _mode = config.billingMode;
    _currency = config.currency;
    _feedback = null;
    _loaded = config;
  }

  void _changed([TextEditingController? field]) {
    _lastStatus = null;
    if (field == _base) {
      _changedAddress = true;
      _key.clear();
    }
    setState(() {
      _feedback = null;
      if (field == _key || field == _base) _results.clear();
      if (field == _color) _results.remove(AiEditMode.color);
      if (field == _image) _results.remove(AiEditMode.image);
    });
  }

  void _noticeStatus(String text, {bool error = false}) {
    setState(() {
      _feedback = text;
      _errorState = error;
    });
    _revealStatus(_status);
  }

  void _revealStatus(GlobalKey key) {
    _lastStatus = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!active || key != _lastStatus) return;
      final status = key.currentContext;
      if (status != null) {
        final tall =
            status.size!.height >
            Scrollable.of(status).position.viewportDimension;
        Scrollable.ensureVisible(status, alignment: tall ? 0 : .65);
      }
    });
  }

  // A model test only needs its own draft ID and the provider credentials.
  // An unfinished billing path or the other model must not block the request.
  AiServiceConfig _checkedConfig([AiEditMode? test]) {
    final billing = test == null ? _mode : AiBillingMode.none;
    final config = AiServiceConfig(
      provider: _provider,
      baseUrl: _base.text.trim(),
      apiKey: _keepKey && _key.text.isEmpty
          ? _loaded!.apiKey
          : _key.text.trim(),
      colorModel: test == AiEditMode.image ? '' : _color.text.trim(),
      imageModel: test == AiEditMode.color ? '' : _image.text.trim(),
      billingMode: billing,
      billingPath: billing == AiBillingMode.none ? '' : _path.text.trim(),
      billingField: billing == AiBillingMode.none ? '' : _field.text.trim(),
      currency: _currency,
    );
    if (!config.hasKey) {
      throw AiServiceException(
        _changedAddress && _loaded!.hasKey
            ? '服务地址已更改，请重新填写 API Key。'
            : '请先填写 API Key。',
      );
    }
    config.validate();
    config.checkImageModel();
    if (!config.canColor && !config.canGenerate) {
      throw const AiServiceException('请至少填写一个调色或出图模型。');
    }
    return config;
  }

  Future<void> _save() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    try {
      final config = _checkedConfig();
      setState(() {
        _saving = true;
        _feedback = null;
      });
      await AiServiceStore(owner: widget.owner).save(config);
      if (_provider != _activeProvider ||
          _account(widget.owner, config) != _account(widget.owner, _loaded!)) {
        _lastQuery = null;
      }
      if (mounted && active && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on AiServiceException catch (e) {
      if (active) _noticeStatus(e.message, error: true);
    } catch (_) {
      if (active) _noticeStatus('未能保存设置，请重试。', error: true);
    } finally {
      if (active) setState(() => _saving = false);
    }
  }

  Future<void> _test(AiEditMode mode) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final owner = widget.owner;
    final image = mode == AiEditMode.image;
    final run = image ? AiImageRun() : null;
    AiServiceConfig? sent;
    AiServiceException? failure;
    var status = _TestStatus.failed;
    var message = '未能加载内置测试色卡，未发起请求。';
    setState(() {
      _testing = mode;
      _imageRun = run;
      _results.remove(mode);
      _feedback = null;
    });
    if (image) _revealStatus(_progressKey);
    try {
      final api = request = widget.api(_checkedConfig(mode));
      final chart = await rootBundle.load('assets/ai-test-chart.jpg');
      if (!mounted ||
          !active ||
          _testing == null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final jpeg = chart.buffer.asUint8List(
        chart.offsetInBytes,
        chart.lengthInBytes,
      );
      sent = api.config;
      if (run != null) {
        run.waitForModel(submittingTask: api.config.supportsImageTasks);
        final bytes = await api.generate(
          jpeg: jpeg,
          prompt: '保留色卡网格布局，把红色色块改成橙色，返回一张编辑后的图片。',
          useTask: api.config.supportsImageTasks,
          onTaskStatus: run.taskStatus,
          onReceive: run.receive,
        );
        if (!active || _testing == null) return;
        run.checkImage();
        final size = await validateAiTestImage(bytes);
        message = '已解码 ${size.width} × ${size.height} 图片，未保存。';
      } else {
        await api.adjust(
          jpeg: jpeg,
          prompt: '分析测试色卡，在保留灰阶细节的同时略微提高色温，返回简短的调色参数。',
        );
        message = '已收到可用于修图的调色参数。';
      }
      status = _TestStatus.success;
    } on AiServiceException catch (e) {
      failure = e;
      message = e.requestId == null
          ? e.message
          : '${e.message}\n请求 ID  ${e.requestId}';
    } catch (_) {
      if (sent != null) message = '未能完成测试，请检查网络和模型设置。';
    } finally {
      _imageRun = null;
      run?.dispose();
      if (_testing == null) {
        status = _TestStatus.stopped;
        message = sent != null ? '请求已发出，服务商仍可能继续处理并计费。' : '未发起请求。';
      }
      if (sent != null) {
        recordAiModelTestDiagnostic(
          owner: owner,
          provider: sent.provider,
          model: image ? sent.imageModel : sent.colorModel,
          image: image,
          success: status == _TestStatus.success,
          stopped: status == _TestStatus.stopped,
          httpStatus: failure?.httpStatus,
          errorCode: failure?.errorCode,
          requestId: failure?.requestId,
        );
        unawaited(
          recordAiCall(
            owner: owner,
            generated: image,
            success: status == _TestStatus.success,
            test: true,
          ),
        );
      }
      if (active) {
        setState(() {
          _testing = null;
          request = null;
          _results[mode] = (status: status, message: message);
        });
        _revealStatus(_testKeys[mode]!);
      }
    }
  }

  void _stopTest() {
    _testing = null;
    request?.cancel();
  }

  Widget _testButton(AiEditMode mode) {
    final color = mode == AiEditMode.color;
    final field = color ? _color : _image;
    final label = color ? '调色' : '出图';
    return Expanded(
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        ),
        onPressed: _busy || field.text.trim().isEmpty
            ? null
            : () => _test(mode),
        child: Text(
          _testing == mode ? '$label测试中…' : '测试$label',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  Future<void> _removeKey() async {
    if (_busy || confirmation != null) return;
    final route = confirmation = DialogRoute<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('移除本机密钥？'),
        content: Text('仅移除「${_provider.label}」的密钥，保留服务地址和模型。其他服务商的设置不受影响。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认移除'),
          ),
        ],
      ),
    );
    final remove = await Navigator.of(context, rootNavigator: true).push(route);
    confirmation = null;
    if (!active || remove != true) return;
    setState(() => _saving = true);
    try {
      final empty = _loaded!.withoutKey();
      await AiServiceStore(owner: widget.owner).save(empty, activate: false);
      _lastQuery = null;
      if (!active) return;
      _loaded = empty;
      _saved[empty.provider] = empty;
      _key.clear();
      _results.clear();
      _noticeStatus('本机密钥已移除。');
    } catch (_) {
      if (active) _noticeStatus('移除失败，请重试。', error: true);
    } finally {
      if (active) setState(() => _saving = false);
    }
  }

  Widget _row(String label, Widget field) {
    final title = Text(label, style: _fieldStyle);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth < 280 * scale || scale > 1.35) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [title, const SizedBox(height: 5), field],
            );
          }
          return Row(
            children: [
              SizedBox(width: 80 * scale, child: title),
              Expanded(child: field),
            ],
          );
        },
      ),
    );
  }

  Widget _text(
    String label,
    TextEditingController c,
    String hint, {
    bool secret = false,
  }) => _row(
    label,
    Semantics(
      key: ValueKey((_provider, label)),
      label: label,
      child: TextField(
        key: ValueKey('ai-field-$label'),
        controller: c,
        enabled: !_busy,
        obscureText: secret,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: !secret,
        autofillHints: null,
        keyboardType: secret
            ? TextInputType.visiblePassword
            : c == _base
            ? TextInputType.url
            : TextInputType.text,
        textInputAction: TextInputAction.next,
        style: _fieldStyle,
        decoration: _decoration(hint),
        onChanged: (_) => _changed(c),
      ),
    ),
  );

  Widget _select<T>(
    String title,
    T value,
    Map<T, String> options,
    ValueChanged<T> change,
  ) => _row(
    title,
    DropdownButtonFormField<T>(
      key: ValueKey('ai-field-$title'),
      initialValue: value,
      decoration: _decoration(''),
      dropdownColor: _sheet,
      borderRadius: BorderRadius.circular(12),
      iconEnabledColor: _secondary,
      isExpanded: true,
      itemHeight: null,
      style: Theme.of(context).textTheme.bodyMedium!.merge(_fieldStyle),
      items: [
        for (final option in options.entries)
          DropdownMenuItem(value: option.key, child: Text(option.value)),
      ],
      onChanged: _busy
          ? null
          : (v) {
              if (v != null && active) {
                change(v);
                _changed();
              }
            },
    ),
  );

  // Preset IDs can change over time. Always allow a provider-specific model
  // or endpoint ID without changing its request protocol or moving its key.
  List<Widget> _model(
    String title,
    TextEditingController field,
    Map<String, String> choices,
  ) {
    const manual = '__manual__';
    return [
      _select(
        title,
        _manual.contains(field) ? manual : field.text,
        {...choices, manual: '手动填写 ID', '': '不启用'},
        (id) {
          _results.remove(
            field == _color ? AiEditMode.color : AiEditMode.image,
          );
          if (id == manual) {
            _manual.add(field);
          } else {
            _manual.remove(field);
            field.text = id;
          }
        },
      ),
      if (_manual.contains(field)) _text('$title ID', field, '输入模型 ID'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_loaded == null) {
      return _Panel('AI 服务设置', [
        if (_feedback == null)
          const LinearProgressIndicator()
        else
          TextButton(onPressed: _load, child: Text(_feedback!)),
      ]);
    }
    return PopScope(
      canPop: !_saving,
      child: _Panel(
        'AI 服务设置',
        [
          const Text('各服务商的密钥和设置仅保存在本机，不会保存到 Huevia 云端。', style: _small),
          _notice('调用时向所选服务商发送 API Key。只有确认修图后，才会发送你的照片预览和修图要求。'),
          _select('服务商', _provider, {
            for (final p in AiProvider.values) p: p.label,
          }, _chooseProvider),
          if (_custom) ...[
            _notice('填写兼容 OpenAI 的 HTTPS 服务地址，包含版本路径。'),
            _text('服务地址', _base, 'https://studio.example/v1'),
          ] else
            _notice(
              '${_loaded!.host}${_provider == AiProvider.aliyun || _provider == AiProvider.doubao ? ' · 北京' : ''}',
            ),
          if (_provider == AiProvider.openai)
            _notice('使用 OpenAI API Key，API 与 ChatGPT 订阅分开计费。'),
          _text(
            'API Key',
            _key,
            _keepKey ? '已保存，留空保留' : '输入服务商密钥',
            secret: true,
          ),
          if (_loaded!.hasKey)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _busy ? null : _removeKey,
                child: const Text('移除本机密钥'),
              ),
            ),
          if (_loaded!.hasKey && _changedAddress)
            const Text('服务地址已更改，需要重新填写密钥。', style: _small),
          if (_custom) ...[
            _text('调色模型', _color, '视觉模型 ID'),
            _text('出图模型', _image, '图片编辑模型 ID'),
          ] else ...[
            ..._model('调色模型', _color, _provider.colorModels),
            ..._model('出图模型', _image, _provider.imageModels),
            if (_provider == AiProvider.openai &&
                !_manual.contains(_image) &&
                _image.text.isNotEmpty)
              _notice('Flare 出图更快，Sunburst 更注重细节。'),
          ],
          _notice('每次测试调用一次模型，可能产生费用。\n仅使用内置色卡，不上传你的照片。'),
          Row(
            children: [
              _testButton(AiEditMode.color),
              const SizedBox(width: 8),
              _testButton(AiEditMode.image),
            ],
          ),
          if (_imageRun case final run?)
            AiImageProgress(
              key: _progressKey,
              run: run,
              test: true,
              onStop: _stopTest,
            )
          else if (_testing != null)
            TextButton(onPressed: _stopTest, child: const Text('停止等待')),
          for (final mode in AiEditMode.values)
            if (_results[mode] case final result?)
              _ModelFeedback(
                mode,
                result.status,
                result.message,
                key: _testKeys[mode],
              ),
          if (_custom) ...[
            _select(
              '账单接口',
              _mode,
              const {
                AiBillingMode.none: '不支持查询',
                AiBillingMode.balance: '可查余额',
                AiBillingMode.usage: '仅查用量',
              },
              (v) {
                _mode = v;
              },
            ),
            if (_mode != AiBillingMode.none) ...[
              _text(
                'GET 路径',
                _path,
                _mode == AiBillingMode.balance
                    ? '/billing/balance'
                    : '/billing/usage',
              ),
              _text(
                '返回字段',
                _field,
                _mode == AiBillingMode.balance
                    ? 'data.balance'
                    : 'data.requests',
              ),
              if (_mode == AiBillingMode.balance)
                _select('币种', _currency, const {
                  'CNY': '人民币 CNY',
                  'USD': '美元 USD',
                }, (v) => _currency = v),
              _notice('路径追加在服务地址之后，也可填同源 HTTPS 网址。请按服务商文档填写数值字段。'),
            ] else
              _notice('仅记录本机调用，不查询服务商账单。'),
          ] else
            const Text('本机保留最近的调用记录，余额请在服务商后台查看。', style: _small),
          if (_feedback != null)
            KeyedSubtree(
              key: _status,
              child: _notice(_feedback!, error: _errorState),
            ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(_saving ? '保存中…' : '保存设置', textAlign: TextAlign.center),
          ),
        ],
        busy: _saving,
        action: TextButton(
          onPressed: _busy || _provider != _activeProvider || _changedAddress
              ? null
              : _usage,
          child: const Text('余额与用量', style: TextStyle(fontSize: 12)),
        ),
      ),
    );
  }
}

class _Usage extends _AccountSheet {
  const _Usage(
    super.owner,
    super.session,
    super.api, {
    this.fromSettings = false,
  });
  final bool fromSettings;
  @override
  State<_Usage> createState() => _UsageState();
}

class _UsageState extends _AccountSheetState<_Usage> {
  AiServiceConfig? _config;
  String? _errorText;
  List<_Call>? _log;

  @override
  void initState() {
    super.initState();
    if (active) _load();
  }

  Future<void> _load() async {
    try {
      final config = await AiServiceStore(owner: widget.owner).load();
      if (!active) return;
      setState(() {
        _config = config;
        _errorText = null;
      });
    } catch (_) {
      if (active) setState(() => _errorText = '无法读取本机设置，请重试。');
      return;
    }
    try {
      await _logWrites;
      if (!active) return;
      final calls = await _Call.recent(widget.owner);
      if (active) setState(() => _log = calls);
    } catch (_) {
      if (active) setState(() => _log = const []);
    }
  }

  Future<void> _settings() async {
    if (!active || request != null) return;
    if (widget.fromSettings) {
      Navigator.pop(context);
      return;
    }
    await showAiServiceSettings(
      context,
      owner: widget.owner,
      state: widget.session,
      createApi: widget.api,
    );
    if (!active) return;
    setState(() => _config = null);
    await _load();
  }

  Future<void> _refresh() async {
    final config = _config;
    if (!active || request != null || config == null || !config.canQuery) {
      return;
    }
    try {
      final api = widget.api(config);
      setState(() {
        request = api;
        _errorText = null;
      });
      final value = await api.queryBalance();
      if (!mounted || !active || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _lastQuery = (
        id: _account(widget.owner, config),
        value: _number(config, value),
        at: DateTime.now(),
      );
    } on AiServiceException catch (e) {
      if (active) _errorText = e.message;
    } catch (_) {
      if (active) _errorText = '未能读取账户数据，请检查网络与接口设置。';
    } finally {
      if (active) setState(() => request = null);
    }
  }

  Widget _entry(_Call call) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 9),
    child: Row(
      children: [
        HueIcon(
          call.generated ? HueIconKind.album : HueIconKind.adjust,
          size: 18,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 9,
            children: [
              Text(
                call.test
                    ? (call.generated ? '出图测试' : '调色测试')
                    : (call.generated ? '生成新图' : '参数调色'),
                style: _fieldStyle,
              ),
              Text(_timestamp(call.time), style: _small),
              Text(call.success ? '成功' : '未完成', style: _small),
            ],
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final config = _config;
    if (config == null) {
      return _Panel('余额与用量', [
        if (_errorText == null)
          const LinearProgressIndicator()
        else
          TextButton(onPressed: _load, child: Text(_errorText!)),
      ]);
    }
    final canQuery = config.hasKey && config.canQuery;
    final unit = config.billingMode == AiBillingMode.balance ? '余额' : '用量';
    final cached = _lastQuery?.id == _account(widget.owner, config)
        ? _lastQuery
        : null;
    return _Panel('余额与用量', [
      if (config.hasKey) Text(config.host, style: _small),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 10,
        children: [
          Text(
            !config.hasKey
                ? '尚未接入'
                : !canQuery
                ? '不支持查询'
                : cached?.value ?? '尚未查询',
            style: TextStyle(
              fontSize: cached != null ? 28 : 21,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (canQuery)
            TextButton.icon(
              onPressed: request != null ? null : _refresh,
              icon: const HueIcon(
                HueIconKind.refresh,
                color: _accent,
                size: 17,
              ),
              label: Text(request == null ? '刷新$unit' : '查询中…'),
            ),
        ],
      ),
      if (cached != null)
        _notice(
          '${_errorText == null ? '上次查询' : '上次结果'} · ${_timestamp(cached.at)}',
        )
      else if (!canQuery)
        _notice('仅显示本机调用记录，不推算余额。'),
      if (_errorText != null) _notice(_errorText!, error: true),
      const Divider(height: 22),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('本机调用记录', style: TextStyle(fontWeight: FontWeight.w600)),
          TextButton.icon(
            onPressed: request == null ? _settings : null,
            icon: const HueIcon(HueIconKind.settings, color: _accent, size: 17),
            label: Text(widget.fromSettings ? '返回设置' : '服务设置'),
          ),
        ],
      ),
      if (_log == null)
        const LinearProgressIndicator()
      else if (_log!.isEmpty)
        _notice('还没有发起过修图或模型测试。')
      else
        ..._log!.map(_entry),
      _notice('仅记录此账号在本机最近 $_limit 次修图和模型测试。请求未完成也可能产生费用，实际费用以服务商账单为准。'),
    ]);
  }
}
