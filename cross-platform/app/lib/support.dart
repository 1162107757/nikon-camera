import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'domain.dart';
import 'support_inbox_api.dart';
import 'support_share_image.dart';
import 'theme.dart';
import 'widgets.dart';

bool supportReminderDue({required double probability, required double draw}) =>
    probability.isFinite && draw >= 0 && draw < probability.clamp(0, 1);

class SupportMethod {
  const SupportMethod(this.id, this.payee, this.image);

  final String id, payee;
  final Uri image;

  String get title => id == 'wechat' ? '微信' : '支付宝';
  String get codeLabel => id == 'wechat' ? '微信赞赏码' : '支付宝收款码';
}

class SupportSettings {
  const SupportSettings(this.description, this.probability, this.methods);

  factory SupportSettings.fromJson(Json data) {
    if (data['enabled'] != true) return const SupportSettings('', 0, []);
    final description = data['description'];
    final probability = data['promptProbability'];
    final entries = data['channels'];
    final methods = <SupportMethod>[];
    if (entries is List) {
      for (final id in ['wechat', 'alipay']) {
        for (final entry in entries.whereType<Map>()) {
          if (entry['id'] != id ||
              entry['payee'] is! String ||
              entry['imageUrl'] is! String) {
            continue;
          }
          final payee = (entry['payee'] as String).trim();
          final location = Uri.tryParse(entry['imageUrl'] as String);
          final image = location == null
              ? null
              : SupportService.endpoint.resolveUri(location);
          if (payee.isNotEmpty &&
              payee.runes.length <= 40 &&
              image != null &&
              SupportService.validImage(id, image)) {
            methods.add(SupportMethod(id, payee, image));
            break;
          }
        }
      }
    }
    return SupportSettings(
      description is String &&
              description.trim().isNotEmpty &&
              description.runes.length <= 100
          ? description.trim()
          : '欢迎自愿支持后续开发与维护。',
      probability is num && probability.isFinite
          ? probability.clamp(0, 1).toDouble()
          : 0,
      List.unmodifiable(methods),
    );
  }

  final String description;
  final double probability;
  final List<SupportMethod> methods;

  bool get enabled => methods.isNotEmpty;
}

class SupportService {
  static final endpoint = Uri.https('huevia.cc', '/preset-library/app/support');
  static final _imageHash = RegExp(r'^[a-f0-9]{64}$');

  static bool validImage(String id, Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == endpoint.host &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      uri.path.startsWith('${endpoint.path}/qr/$id/') &&
      uri.pathSegments.length == 6 &&
      _imageHash.hasMatch(uri.pathSegments.last);

  const SupportService();

  Future<SupportSettings> settings() async {
    final file = await _read(endpoint, 'application/json', 8192);
    return SupportSettings.fromJson(object(jsonDecode(utf8.decode(file.$1))));
  }

  Future<String> note(SupportMethod method, String requestId) =>
      const SupportInboxApi().donationNote(method.id, requestId);

  Future<(Uint8List, String)> image(SupportMethod method) async {
    if (!validImage(method.id, method.image)) {
      throw const AppFailure('二维码地址无效。');
    }
    final file = await _read(method.image, 'image/png,image/jpeg', 512 * 1024);
    if (!['image/png', 'image/jpeg'].contains(file.$2) ||
        sha256.convert(file.$1).toString() != method.image.pathSegments.last) {
      throw const AppFailure('二维码校验未通过。');
    }
    return file;
  }

  Future<(Uint8List, String)> _read(Uri uri, String accept, int maximum) async {
    const timeout = Duration(seconds: 8);
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, accept);
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200 || response.contentLength > maximum) {
        throw const AppFailure('支持方式暂不可用。');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final block in response.timeout(timeout)) {
        bytes.add(block);
        if (bytes.length > maximum) throw const AppFailure('二维码或配置文件过大。');
      }
      return (bytes.takeBytes(), response.headers.contentType?.mimeType ?? '');
    } finally {
      client.close(force: true);
    }
  }
}

class SupportPage extends StatefulWidget {
  const SupportPage({
    super.key,
    this.settings,
    this.service = const SupportService(),
  });

  final SupportSettings? settings;
  final SupportService service;

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  SupportSettings? settings;
  int selected = 0;
  bool sharing = false, settingsFailed = false;
  Future<(Uint8List, String)>? image;
  final requestIds = <String, String>{};
  final notes = <String, Future<String>>{};

  SupportMethod get method => settings!.methods[selected];

  @override
  void initState() {
    super.initState();
    settings = widget.settings;
    if (settings == null) unawaited(loadSettings());
  }

  Future<void> loadSettings() async {
    if (settingsFailed) setState(() => settingsFailed = false);
    try {
      final loaded = await widget.service.settings();
      if (mounted) setState(() => settings = loaded);
    } catch (_) {
      if (mounted) setState(() => settingsFailed = true);
    }
  }

  void choose(int index) {
    if (index == selected) return;
    setState(() {
      selected = index;
      image = null;
    });
  }

  Future<void> copyNote(String note) async {
    try {
      await Clipboard.setData(ClipboardData(text: note));
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已复制付款备注')));
      }
    } catch (failure) {
      if (mounted) report(context, failure);
    }
  }

  Future<void> share((Uint8List, String) file, String? note) async {
    if (sharing) return;
    final channel = method;
    setState(() => sharing = true);
    try {
      var (bytes, mime) = file;
      String? shareText;
      if (note != null) {
        try {
          bytes = await composeSupportSharePng(
            qrBytes: bytes,
            paymentNote: note,
            channelName: channel.title,
          );
          mime = 'image/png';
        } catch (_) {
          shareText = '付款时请填写备注 $note';
        }
      }
      if (!mounted) return;
      final name =
          'Huevia-${channel.id}.${mime == 'image/png' ? 'png' : 'jpg'}';
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, mimeType: mime)],
          fileNameOverrides: [name],
          text: shareText,
          sharePositionOrigin: shareAnchor(context),
        ),
      );
    } catch (failure) {
      if (mounted) report(context, failure);
    } finally {
      if (mounted) setState(() => sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HuePalette.of(context);
    final loaded = settings;
    return Scaffold(
      appBar: const HueHeader(title: '支持开发', back: true),
      body: SafeArea(
        top: false,
        child: loaded == null
            ? Center(
                child: settingsFailed
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('暂时无法加载打赏方式。'),
                          TextButton(
                            onPressed: () {
                              if (settingsFailed) unawaited(loadSettings());
                            },
                            child: const Text('重试'),
                          ),
                        ],
                      )
                    : const CircularProgressIndicator(
                        semanticsLabel: '正在加载打赏方式',
                      ),
              )
            : !loaded.enabled
            ? const Center(child: Text('打赏暂未开放。'))
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(24, 26, 24, 20),
                    children: [
                      Text(
                        '支持 Huevia',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        loaded.description,
                        style: TextStyle(color: palette.secondary, height: 1.6),
                      ),
                      if (loaded.methods.length > 1) ...[
                        const SizedBox(height: 24),
                        SegmentedButton<int>(
                          segments: [
                            for (final (index, value) in loaded.methods.indexed)
                              ButtonSegment(
                                value: index,
                                label: Text(value.title),
                              ),
                          ],
                          selected: {selected},
                          showSelectedIcon: false,
                          onSelectionChanged: sharing
                              ? null
                              : (selection) => choose(selection.single),
                        ),
                      ],
                      const SizedBox(height: 18),
                      qrCard(context, palette),
                      const SizedBox(height: 20),
                      Text(
                        '谢谢你使用 Huevia。',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.secondary),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget qrCard(BuildContext context, HuePalette palette) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: palette.card,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: palette.outline),
    ),
    child: Column(
      children: [
        Text(
          method.codeLabel,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 15),
        paymentCode(context, palette),
        Divider(color: palette.outline),
        const SizedBox(height: 8),
        Text(
          '收款方 · ${method.payee}',
          textAlign: TextAlign.center,
          style: TextStyle(color: palette.secondary),
        ),
      ],
    ),
  );

  Widget paymentCode(BuildContext context, HuePalette palette) {
    final channel = method;
    final id = channel.id;
    Future<String> request() => widget.service.note(
      channel,
      requestIds.putIfAbsent(id, supportRequestId),
    );
    return FutureBuilder<String>(
      key: ValueKey('support-note-$id'),
      future: notes.putIfAbsent(id, request),
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        final note = ready ? snapshot.data : null;
        return Column(
          children: [
            if (!ready)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text('正在生成付款备注…'),
              )
            else if (note == null) ...[
              const Text('付款备注服务暂不可用，仍可扫码付款。', textAlign: TextAlign.center),
              TextButton(
                onPressed: () {
                  setState(() {
                    notes[id] = request();
                  });
                },
                child: const Text('重试生成备注'),
              ),
            ] else ...[
              const Text('付款页有备注栏时，请粘贴以下编号。'),
              const SizedBox(height: 4),
              SelectableText(
                note,
                key: const Key('support-payment-note'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              TextButton.icon(
                key: const Key('support-copy-note'),
                onPressed: () => copyNote(note),
                icon: const Icon(Icons.content_copy_outlined, size: 18),
                label: const Text('复制备注'),
              ),
            ],
            const SizedBox(height: 8),
            paymentQr(image ??= widget.service.image(channel), note),
            if (note != null)
              TextButton(
                onPressed: sharing
                    ? null
                    : () => setState(() {
                        requestIds.remove(id);
                        notes[id] = request();
                      }),
                child: Text(
                  '生成新备注',
                  style: TextStyle(color: palette.secondary),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget paymentQr(Future<(Uint8List, String)> pending, String? note) =>
      FutureBuilder<(Uint8List, String)>(
        key: ValueKey(method.id),
        future: pending,
        builder: (context, snapshot) {
          final file = snapshot.connectionState == ConnectionState.done
              ? snapshot.data
              : null;
          return Column(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 216),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: file != null
                      ? ColoredBox(
                          color: Colors.white,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Image.memory(
                              file.$1,
                              fit: BoxFit.contain,
                              semanticLabel: method.codeLabel,
                              errorBuilder: (_, _, _) =>
                                  const Center(child: Text('二维码暂不可用。')),
                            ),
                          ),
                        )
                      : Center(
                          child: snapshot.hasError
                              ? TextButton(
                                  onPressed: () {
                                    setState(() {
                                      image = widget.service.image(method);
                                    });
                                  },
                                  child: const Text('重新加载二维码'),
                                )
                              : const CircularProgressIndicator(),
                        ),
                ),
              ),
              if (file != null) ...[
                const SizedBox(height: 10),
                Text('请用${method.title}扫一扫', textAlign: TextAlign.center),
                TextButton(
                  onPressed: sharing ? null : () => share(file, note),
                  child: Text(note == null ? '分享二维码' : '分享带备注的二维码'),
                ),
              ],
            ],
          );
        },
      );
}
