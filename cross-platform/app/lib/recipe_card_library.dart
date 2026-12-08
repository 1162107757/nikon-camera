import 'dart:io';

import 'package:path/path.dart' as p;

import 'creative_workflows.dart';
import 'domain.dart';
import 'recipe_card.dart';
import 'workflow_archive.dart';

class RecipeCardLibrary {
  RecipeCardLibrary(AppState state)
    : archive = WorkflowArchive(CreativeStore(state), 'cards');
  final WorkflowArchive archive;
  File image(String id) =>
      File(p.join(archive.file(id).parent.path, '$id.png'));
  File bundle(String id) =>
      File(p.join(archive.file(id).parent.path, '$id.huevia'));
  Future<Json> add(String name, String imagePath, String bundlePath) async {
    archive.store.check();
    final png = await File(imagePath).readAsBytes(),
        payload = await File(bundlePath).readAsBytes();
    if (!workflowEqual(readRecipeCard(png), readRecipeCard(payload))) {
      throw const AppFailure('配方卡与配方包不一致，请重新生成。');
    }
    final id = workflowId();
    await archive.directory.create(recursive: true);
    await image(id).writeAsBytes(png, flush: true);
    await bundle(id).writeAsBytes(payload, flush: true);
    archive.store.check();
    final row = <String, dynamic>{
      'id': id,
      'name': name.trim(),
      'created': DateTime.now().millisecondsSinceEpoch,
    };
    await archive.write(id, row);
    return row;
  }

  Future<void> rename(String id, String name) async {
    final value = name.trim();
    if (value.isEmpty || value.length > 40) {
      throw const AppFailure('名称需为 1–40 个字符。');
    }
    final data = await archive.read(id);
    data['name'] = value;
    await archive.write(id, data);
  }

  Future<void> remove(String id) async {
    await archive.read(id);
    // Only files derived from this owner's validated receipt ID may be removed.
    for (final file in [image(id), bundle(id)]) {
      archive.store.check();
      if (await file.exists()) await file.delete();
    }
    await archive.remove(id);
  }
}
