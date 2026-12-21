import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../constants/colors.dart';
import '../../../providers/tr_ext.dart';
import '../../../services/progress_sync_service.dart';
import '../../../stores/auth_store.dart';

/// Sign-out that first checks the student's progress is saved to their
/// account. Progress not yet on the server is lost if the app's data is
/// cleared or the app is reinstalled after signing out, so the student is
/// asked: save and sign out / sign out anyway / cancel.
Future<void> signOutWithBackupCheck(BuildContext context, WidgetRef ref) async {
  final uid = ref.read(currentUserProvider)?.id ?? '';
  final sync = ref.read(progressSyncServiceProvider);
  var unsaved = false;
  try {
    unsaved = uid.isNotEmpty && await sync.hasUnsavedChanges(uid);
  } catch (_) {}

  if (unsaved) {
    if (!context.mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: MitraColors.bgCard,
        title: Text(ref.trNow(
            'signout_unsaved_title', 'Save your progress first?')),
        content: Text(ref.trNow(
            'signout_unsaved_body',
            "Some of your progress isn't saved to your account yet. If you "
                "sign out and then clear the app's data or reinstall, it will "
                'be lost.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: Text(ref.trNow('btn_cancel', 'Cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'anyway'),
              child: Text(ref.trNow('signout_anyway', 'Sign out anyway'),
                  style: const TextStyle(color: MitraColors.crimson))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: Text(
                ref.trNow('signout_save_and_sign_out', 'Save and sign out'),
                style: const TextStyle(
                    color: MitraColors.saffron, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (choice == null || choice == 'cancel') return;

    if (choice == 'save') {
      if (!context.mounted) return;
      final result = await _withSpinner(context, ref, sync.saveNow(uid));
      if (result != ProgressSaveResult.saved) {
        // Queued writes are dropped once the student signs out (the server
        // only accepts a student's own signed-in writes), so say so.
        if (!context.mounted) return;
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: MitraColors.bgCard,
            title: Text(ref.trNow('signout_save_failed_title', "Couldn't save")),
            content: Text(ref.trNow(
                'signout_save_failed_body',
                "Your latest progress couldn't be saved right now (no "
                    "internet, or you're outside your home state). It stays "
                    "on this phone. Don't clear the app's data or reinstall "
                    'until it is saved.')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ref.trNow('signout_anyway', 'Sign out anyway'),
                      style: const TextStyle(color: MitraColors.crimson))),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(ref.trNow('signout_stay', 'Stay signed in'),
                    style: const TextStyle(
                        color: MitraColors.saffron,
                        fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        );
        if (go != true) return;
      }
    }
  }
  await ref.read(authProvider.notifier).logout();
}

/// Runs [work] behind a small "Saving…" dialog that can't be dismissed.
Future<T> _withSpinner<T>(
    BuildContext context, WidgetRef ref, Future<T> work) async {
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: MitraColors.bgCard,
        content: Row(children: [
          const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5)),
          const SizedBox(width: 16),
          Text(ref.trNow('progress_saving', 'Saving…')),
        ]),
      ),
    ),
  );
  try {
    return await work;
  } finally {
    if (nav.mounted) nav.pop();
  }
}
