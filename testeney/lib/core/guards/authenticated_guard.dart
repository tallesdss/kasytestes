import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:testeney/components/kasy_spinner.dart';
import 'package:testeney/core/data/models/user.dart';
import 'package:testeney/core/guards/guard.dart';
import 'package:testeney/core/states/user_state_notifier.dart';
import 'package:testeney/core/theme/theme.dart';

class AuthenticatedGuard extends ConsumerWidget {
  final Widget child;
  final String fallbackRoute;

  const AuthenticatedGuard({
    super.key,
    required this.child,
    required this.fallbackRoute,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(userStateNotifierProvider);
    if (authState.user.isLoading) {
      return Material(
        color: context.colors.background,
        child: const Center(child: KasySpinner()),
      );
    }
    return Guard(
      canActivate: Future.value(switch (authState.user) {
        AuthenticatedUserData() => true,
        AnonymousUserData(:final id) => id != null,
        _ => false,
      }),
      fallbackRoute: fallbackRoute,
      child: child,
    );
  }
}
