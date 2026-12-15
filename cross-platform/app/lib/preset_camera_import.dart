import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import 'camera.dart';
import 'camera_slots.dart';
import 'domain.dart';
import 'widgets.dart';

Future<bool> openPresetCameraImport(
  BuildContext context,
  AppState state, {
  Preset? preset,
  String? owner,
  Uint8List? convertedBytes,
  String? convertedName,
}) async {
  final importOwner = owner ?? (state.session['user']?['id'] as String? ?? '');
  bool current() =>
      state.session['logoutPending'] != true &&
      (state.session['user']?['id'] as String? ?? '') == importOwner;

  if (!current()) return false;
  var bytes = convertedBytes;
  var filename = convertedName;
  var displayName = convertedName;
  if (bytes == null && preset != null && preset.online) {
    final source = await state.core.call('online.cameraSource', {
      'preset': preset.data,
      'owner': importOwner,
    });
    if (!context.mounted || !current()) return false;
    final encoded = source['fileBase64'];
    final format = source['fileFormat'];
    if (encoded is! String ||
        format is! String ||
        !{'ncp', 'np2', 'np3'}.contains(format.toLowerCase())) {
      throw const AppFailure('未能读取在线预设文件，请重试。');
    }
    final extension = format.toLowerCase();
    bytes = base64Decode(encoded);
    filename = 'online-preset.$extension';
    final originalName = preset.data['originalFileName'];
    displayName = originalName is String && originalName.trim().isNotEmpty
        ? originalName
        : '${preset.name}.$extension';
  }

  if (bytes != null &&
      (bytes.isEmpty ||
          filename == null ||
          !RegExp(
            r'^[^\\/:*?"<>|\x00-\x1f]+\.(ncp|np2|np3)$',
            caseSensitive: false,
          ).hasMatch(filename))) {
    throw const AppFailure('预设文件无效，请重试。');
  }
  final status = await state.core.call('camera.status');
  if (!context.mounted || !current()) return false;
  if (status['connected'] != true &&
      !await connectCamera(context, state, reuseConnected: true)) {
    return false;
  }
  if (!context.mounted || !current()) return false;

  Directory? staging;
  try {
    String? filePath;
    if (bytes != null) {
      final root = state.core.root;
      if (root.isEmpty) throw const AppFailure('应用资料目录暂不可用。');
      final folder = await Directory(path.join(root, 'preset-conversions'))
          .create(recursive: true);
      staging = await folder.createTemp('camera-');
      final file = await File(path.join(staging.path, filename!))
          .writeAsBytes(bytes, flush: true);
      filePath = file.path;
    }
    if (!context.mounted || !current()) return false;
    final route = MaterialPageRoute<bool>(
      builder: (_) => CameraSlotsPage(
        state: state,
        initialPreset: preset,
        importOwner: importOwner,
        file: filePath,
        name: displayName,
      ),
    );
    final trialSaved = await hueRootPage<bool>(context, route);
    await route.completed;
    return trialSaved == true;
  } finally {
    if (staging != null) {
      try {
        await staging.delete(recursive: true);
      } on FileSystemException {
        // The slot flow is already complete even if temporary cleanup fails.
      }
    }
  }
}
