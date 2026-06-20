import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Opens the full-screen player route, unless we're already in landscape
/// (where the side player pane is always visible) or the route is already
/// on top of the stack (which would duplicate the player and cause the
/// "double tap to close" glitch).
void openPlayer(BuildContext context) {
  final orientation = MediaQuery.of(context).orientation;
  if (orientation == Orientation.landscape) return;

  final location = GoRouter.of(context).state.uri.toString();
  if (location == '/player') return;

  context.push('/player');
}
