import 'package:flutter/material.dart';

import 'domain.dart';
import 'help.dart';
import 'support_inbox_api.dart';
import 'theme.dart';

/// Projects the local export onto the fields needed by the support inbox.
Json feedbackDiagnostics(Json snapshot) {
  final application = object(snapshot['application']);
  final camera = object(snapshot['camera']);
  final stability = object(snapshot['appStability']);
  return {
    'schema': 1,
    'createdAt': snapshot['createdAt'],
    'application': {
      'platform': application['platform'],
      if (application['version'] is String) 'version': application['version'],
      if (application['build'] is int) 'build': application['build'],
    },
    'camera': {
      'available': camera['available'] == true,
      'connected': camera['connected'] == true,
      'totalHandles': camera['totalHandles'],
      'observedObjects': camera['observedObjects'],
      'trace': camera['trace'],
    },
    'appStability': {
      'available': stability['available'] == true,
      'processExitHistoryAvailable':
          stability['processExitHistoryAvailable'] == true,
    },
    'operations': snapshot['operations'],
  };
}

class FeedbackPage extends StatefulWidget {
  const FeedbackPage({
    super.key,
    required this.state,
    this.service = const SupportInboxApi(),
    this.readDiagnostics = diagnosticSnapshot,
  });

  final AppState state;
  final SupportInboxApi service;
  final Future<Json> Function(AppState) readDiagnostics;

  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  final description = TextEditingController();
  final contact = TextEditingController();
  String? requestId, error, receipt;
  Json? attachment;
  bool attachDiagnostics = false, submitting = false;

  @override
  void dispose() {
    description.dispose();
    contact.dispose();
    super.dispose();
  }

  void draftChanged() {
    requestId = null;
    attachment = null;
  }

  Future<void> submit() async {
    if (submitting || receipt != null) return;
    final message = description.text.trim();
    final replyTo = contact.text.trim();
    if (message.isEmpty || message.runes.length > 2000) {
      setState(() => error = '请填写 1 至 2000 字的问题描述。');
      return;
    }
    if (replyTo.runes.length > 120 || replyTo.contains(RegExp(r'[\r\n]'))) {
      setState(() => error = '请填写 120 字以内的单行联系方式。');
      return;
    }

    final id = requestId ??= supportRequestId();
    FocusScope.of(context).unfocus();
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      if (attachDiagnostics && attachment == null) {
        try {
          final snapshot = await widget.readDiagnostics(widget.state);
          if (!mounted) return;
          attachment = feedbackDiagnostics(snapshot);
        } catch (_) {
          throw const AppFailure('诊断暂时无法生成。可重试，或取消勾选后提交。');
        }
      }
      final result = await widget.service.sendFeedback(
        message,
        requestId: id,
        contact: replyTo,
        diagnostics: attachDiagnostics ? attachment : null,
      );
      if (mounted) setState(() => receipt = result);
    } catch (failure) {
      if (mounted) {
        setState(() {
          error = failure is AppFailure ? failure.message : '反馈未能提交，请重试。';
        });
      }
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !submitting,
      child: Scaffold(
        appBar: const HueHeader(title: '问题反馈', back: true),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  if (receipt case final id?) ...[
                    Text(
                      '反馈已提交',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    const Text('反馈编号'),
                    const SizedBox(height: 4),
                    SelectableText(id, key: const Key('feedback-receipt')),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: () => Navigator.maybePop(context),
                      child: const Text('完成'),
                    ),
                  ] else ...[
                    TextField(
                      key: const Key('feedback-message'),
                      controller: description,
                      enabled: !submitting,
                      minLines: 4,
                      maxLines: 7,
                      maxLength: 2000,
                      onChanged: (_) => draftChanged(),
                      decoration: const InputDecoration(
                        labelText: '问题描述',
                        hintText: '你做了什么操作，遇到什么问题？',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('feedback-contact'),
                      controller: contact,
                      enabled: !submitting,
                      maxLength: 120,
                      onChanged: (_) => draftChanged(),
                      decoration: const InputDecoration(labelText: '联系方式（选填）'),
                    ),
                    CheckboxListTile(
                      key: const Key('feedback-attach-diagnostics'),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: attachDiagnostics,
                      onChanged: submitting
                          ? null
                          : (value) => setState(() {
                              attachDiagnostics = value ?? false;
                              draftChanged();
                            }),
                      title: const Text('附带诊断'),
                      subtitle: const Text('提交时自动附上 App 版本、平台、连接和操作日志。'),
                    ),
                    if (error case final message?)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const Key('feedback-submit'),
                      onPressed: submitting ? null : submit,
                      child: Text(submitting ? '正在提交…' : '提交反馈'),
                    ),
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
