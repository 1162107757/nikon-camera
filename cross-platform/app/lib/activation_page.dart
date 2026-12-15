import 'dart:async';

import 'package:flutter/material.dart';

import 'app_activation.dart';
import 'domain.dart';
import 'profile.dart';
import 'theme.dart';
import 'widgets.dart';

class ActivationPage extends StatefulWidget {
  const ActivationPage({super.key, required this.activation});

  final AppActivation activation;

  @override
  State<ActivationPage> createState() => _ActivationPageState();
}

class _ActivationPageState extends State<ActivationPage> {
  final code = TextEditingController();
  String? error;
  bool submitting = false;

  AppActivation get activation => widget.activation;

  @override
  void dispose() {
    code.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() operation) async {
    if (submitting) return;
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      await operation();
    } catch (failure) {
      if (mounted) setState(() => error = '$failure');
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  String _accountName() {
    final user = activation.state.session['user'];
    if (user is Map) {
      final nickname = user['nickname'];
      if (nickname is String && nickname.isNotEmpty) return nickname;
      final username = user['username'];
      if (username is String && username.isNotEmpty) return username;
    }
    return activation.state.signedInOwner;
  }

  Future<bool> confirm(String title, String description, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          content: Text(description),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialog).pop(true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> redeem() async {
    final text = code.text.trim();
    final preview = await activation.preview(text);
    if (!mounted) return;
    final name = _accountName();
    final shortDescription = preview.days == null
        ? '，长期有效'
        : ' ${preview.days} 天';
    final redeemBy = preview.redeemBy;
    if (await confirm(
          '确认兑换',
          '当前账号 $name\n卡密 ${preview.codeHint}\n开通全部功能$shortDescription。${redeemBy == null ? '' : '\n请在 ${formatActivationTime(redeemBy)} 前兑换。'}',
          '确认激活',
        ) &&
        mounted) {
      await activation.redeem(text, preview.account);
      if (mounted) code.clear();
    }
  }

  Future<void> trial() async {
    final owner = activation.state.signedInOwner;
    final days = activation.trialDays;
    final description = days == null ? '试用从领取时开始。' : '领取后可使用全部功能 $days 天。';
    if (!await confirm(
          '开始试用',
          '当前账号 ${_accountName()}\n$description',
          '确认领取',
        ) ||
        !mounted) {
      return;
    }
    if (activation.state.signedInOwner != owner) {
      throw const AppFailure('登录账号已变化，请重新操作。');
    }
    await activation.claimTrial();
  }

  Future<void> showHelp() => showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: const Text('激活帮助与隐私说明'),
      content: const SingleChildScrollView(
        child: Text(
          '试用和卡密权益绑定 Huevia 账号。重装或换手机后，联网登录原账号即可恢复有效权益。卡密请向管理员索取。\n\n授权核验会用到账号标识、当前安装标识和设备时间。卡密只在核对和兑换时提交。激活到期后，照片、草稿和已导出的文件仍会保留。',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialog).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: activation,
    builder: (context, _) {
      final stage = activation.stage;
      final pending = submitting || activation.pending;
      final message = error ?? activation.notice;
      final days = activation.trialDays;
      final entitlementEnd = activation.entitlementEndLabel;
      final title = switch (stage) {
        ActivationStage.checking => '正在核验授权',
        ActivationStage.onlineRequired => '请联网确认使用状态',
        ActivationStage.signIn => '登录 Huevia',
        ActivationStage.activate => '激活 Huevia',
        ActivationStage.open => '权益与兑换',
      };
      return Scaffold(
        appBar: HueHeader(title: title, back: true),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (stage == ActivationStage.checking)
                      const Center(child: CircularProgressIndicator()),
                    if (stage == ActivationStage.signIn) ...[
                      const Text('登录后即可恢复原有试用或卡密权益。'),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: pending
                            ? null
                            : () => hueRootPage<String>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => AccountPage(
                                    state: activation.state,
                                    forcedLogin: true,
                                    reauthenticate: true,
                                    returnOnSignIn: true,
                                    canReturnAfterSignIn: () =>
                                        activation.stage !=
                                        ActivationStage.signIn,
                                  ),
                                ),
                              ),
                        child: const Text('登录账号'),
                      ),
                    ],
                    if (stage == ActivationStage.onlineRequired) ...[
                      const Text('连接网络后即可核验当前开关与授权状态。'),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: pending
                            ? null
                            : () => unawaited(
                                run(() => activation.refresh(force: true)),
                              ),
                        child: const Text('重新核验'),
                      ),
                    ],
                    if (stage == ActivationStage.activate ||
                        stage == ActivationStage.open) ...[
                      Text('当前账号 ${_accountName()}'),
                      if (entitlementEnd != null) ...[
                        const SizedBox(height: 8),
                        Text(switch ((activation.grantKind, stage)) {
                          ('trial', ActivationStage.open) => '试用中',
                          (_, ActivationStage.open) => '已激活',
                          ('trial', _) => '试用权益',
                          _ => '卡密权益',
                        }),
                        Text(entitlementEnd),
                      ],
                      if (activation.grantExpiresAt case final expires?) ...[
                        const SizedBox(height: 8),
                        Text('离线凭证有效至 ${formatActivationTime(expires)}'),
                      ],
                      if (activation.history.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: const Text('权益记录'),
                          children: [
                            for (final record in activation.history)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  record.kind == 'trial'
                                      ? '试用'
                                      : '卡密 ${record.codeHint ?? ''}',
                                ),
                                subtitle: Text(
                                  '开始于 ${formatActivationTime(record.startsAt)}\n${record.expiresAt == null ? '长期有效' : '有效至 ${formatActivationTime(record.expiresAt!)}'}',
                                ),
                                trailing: record.revoked
                                    ? const Text('已撤回')
                                    : null,
                              ),
                          ],
                        ),
                      ],
                      if (activation.trialNeedsVerification &&
                          stage == ActivationStage.activate) ...[
                        const SizedBox(height: 8),
                        const Text('完成账号核验后可领取试用。'),
                      ],
                      if (activation.trialUsed &&
                          stage == ActivationStage.activate) ...[
                        const SizedBox(height: 8),
                        const Text('此账号的试用已领取。可联网恢复剩余试用，或输入卡密开通。'),
                      ],
                      if (activation.trialAllowed) ...[
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: pending
                              ? null
                              : () => unawaited(run(trial)),
                          child: Text(days == null ? '开始试用' : '开始 $days 天试用'),
                        ),
                      ],
                      const SizedBox(height: 20),
                      TextField(
                        controller: code,
                        maxLength: 128,
                        autocorrect: false,
                        enableSuggestions: false,
                        enabled: !pending,
                        decoration: const InputDecoration(
                          labelText: '卡密',
                          helperText: '请向管理员索取卡密。',
                        ),
                        onSubmitted: (_) => unawaited(run(redeem)),
                      ),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: pending
                            ? null
                            : () => unawaited(run(redeem)),
                        child: const Text('核对卡密'),
                      ),
                      TextButton(
                        onPressed: pending
                            ? null
                            : () => unawaited(
                                run(() => activation.refresh(force: true)),
                              ),
                        child: const Text('联网恢复权益'),
                      ),
                      TextButton(
                        onPressed: pending
                            ? null
                            : () => hueRootPage<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => AccountPage(
                                    state: activation.state,
                                    forcedLogin: !activation.allowsBusiness,
                                  ),
                                ),
                              ),
                        child: const Text('管理账号'),
                      ),
                    ],
                    if (stage != ActivationStage.checking)
                      TextButton(
                        onPressed: showHelp,
                        child: const Text('激活帮助与隐私说明'),
                      ),
                    if (pending) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                    ],
                    if (message != null) ...[
                      const SizedBox(height: 12),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          message,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
