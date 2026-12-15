import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'domain.dart';

bool requireActiveAccess(BuildContext context, AppState state) {
  if (state.core.businessEnabled) return true;
  unawaited(context.push<void>('/activation-details'));
  return false;
}
