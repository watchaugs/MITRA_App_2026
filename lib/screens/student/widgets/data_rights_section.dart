import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../providers/tr_ext.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../constants/colors.dart';
import '../../../services/progress_sync_service.dart';
import '../../../stores/auth_store.dart';

/// "Save my progress now" (cloud copy of progress, with the last save time),
/// and the DPDPA data-rights controls: request a copy of your data, or request
/// account + data deletion. Both write to Firestore `data_requests` (one pending per
/// type); the compliance team actions them from the dashboard. No data is
/// deleted on-device here.
class DataRightsSection extends ConsumerStatefulWidget {
  const DataRightsSection({super.key});
  @override
  ConsumerState<DataRightsSection> createState() => _DataRightsSectionState();
}

class _DataRightsSectionState extends ConsumerState<DataRightsSection> {
  bool _submitting = false;
  bool _saving = false;

  Future<void> _saveProgress() async {
    final uid = ref.read(currentUserProvider)?.id ?? '';
    if (uid.isEmpty) {
      _toast(
          ref.trNow('student_please_sign_in_again', 'Please sign in again.'));
      return;
    }
    setState(() => _saving = true);
    final r = await ref.read(progressSyncServiceProvider).saveNow(uid);
    if (!mounted) return;
    setState(() => _saving = false);
    _toast(switch (r) {
      ProgressSaveResult.saved => ref.trNow(
          'student_progress_saved', 'Progress saved to your account.'),
      ProgressSaveResult.queued => ref.trNow('student_progress_queued',
          "No internet right now. It will be saved when you're online."),
      ProgressSaveResult.notSaved => ref.trNow('student_progress_not_saved',
          "Couldn't save now. Try again with internet, from your home state."),
    });
  }

  String _lastSavedLine() {
    final uid = ref.read(currentUserProvider)?.id ?? '';
    final at = uid.isEmpty
        ? null
        : ref.read(progressSyncServiceProvider).lastSavedAt(uid);
    if (at == null) {
      return ref.trNow(
          'student_progress_not_saved_yet', 'Not saved to your account yet');
    }
    return ref.trpNow('student_progress_last_saved', 'Last saved: {time}',
        {'time': DateFormat('d MMM, h:mm a').format(at)});
  }

  FirebaseFirestore get _db => FirebaseFirestore.instanceFor(
      app: Firebase.app(), databaseId: '(default)');

  Future<void> _submitRequest(String type) async {
    final user = ref.read(currentUserProvider);
    final uid = user?.id;
    if (uid == null) {
      _toast(
          ref.trNow('student_please_sign_in_again', 'Please sign in again.'));
      return;
    }
    setState(() => _submitting = true);
    try {
      await _db.collection('data_requests').doc('${uid}_$type').set({
        'student_id': uid,
        'type': type, // 'export' | 'deletion'
        'status': 'pending',
        'requested_at': FieldValue.serverTimestamp(),
        'student_name': user?.fullName,
        'state': user?.assignedState,
        'class': user?.classGrade,
      });
      _toast(type == 'deletion'
          ? ref.trNow('student_deletion_request_submitted_our_team',
              'Deletion request submitted. Our team will process it per DPDPA.')
          : ref.trNow('student_data_copy_request_submitted_we_will',
              'Data copy request submitted. We will prepare your data per DPDPA.'));
    } catch (_) {
      _toast(ref.trNow('student_could_not_submit_please_try_again',
          'Could not submit. Please try again.'));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _confirmExport() async {
    final ok = await _confirm(
      title: ref.trNow('student_download_my_data', 'Download my data'),
      message: ref.trNow(
          'student_we_will_prepare_a_copy_of',
          'We will prepare a copy of your MITRA data (profile and learning '
              'progress) and share it with you. Under the DPDPA you have the right '
              'to a copy of your personal data.'),
      confirmLabel: ref.trNow('student_request_copy', 'Request copy'),
      danger: false,
    );
    if (ok == true) _submitRequest('export');
  }

  Future<void> _confirmDeletion() async {
    final ok = await _confirm(
      title: ref.trNow('student_delete_my_account', 'Delete my account'),
      message: ref.trNow(
          'student_this_requests_permanent_deletion_of',
          'This requests permanent deletion of your MITRA account and learning '
              'data (profile, XP, progress, quiz history). This cannot be undone '
              'once processed. Some records may be retained in anonymised form '
              'where the law requires.'),
      confirmLabel: ref.trNow('student_request_deletion', 'Request deletion'),
      danger: true,
    );
    if (ok == true) _submitRequest('deletion');
  }

  Future<bool?> _confirm({
    required String title,
    required String message,
    required String confirmLabel,
    required bool danger,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: MitraColors.bgCard,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.tr(ref, 'btn_cancel', 'Cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel,
                style: TextStyle(
                    color: danger ? MitraColors.crimson : MitraColors.saffron,
                    fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;

    Widget tile({
      required String emoji,
      required String label,
      required VoidCallback? onTap,
      Color? labelColor,
      String? subtitle,
      bool busy = false,
    }) =>
        ListTile(
          leading: Text(emoji, style: const TextStyle(fontSize: 20)),
          title: Text(label,
              style: TextStyle(
                  fontFamily: 'Mukta',
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                  color: labelColor ?? onSurface)),
          subtitle: subtitle == null
              ? null
              : Text(subtitle,
                  style: TextStyle(
                      fontFamily: 'Mukta',
                      fontSize: 12,
                      color: onSurface.withValues(alpha: 0.55))),
          trailing: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(Icons.chevron_right,
                  color: onSurface.withValues(alpha: 0.4)),
          onTap: busy ? null : onTap,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6, top: 8),
          child: Text(context.tr(ref, 'student_account_data', 'ACCOUNT & DATA'),
              style: TextStyle(
                  fontFamily: 'SpaceMono',
                  fontSize: 11,
                  letterSpacing: 1,
                  color: onSurface.withValues(alpha: 0.5))),
        ),
        Material(
          color: onSurface.withValues(alpha: 0.05),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(MitraRadius.md),
            side: BorderSide(color: onSurface.withValues(alpha: 0.12)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            tile(
                emoji: '☁️',
                label: context.tr(
                    ref, 'student_save_progress_now', 'Save my progress now'),
                subtitle: _lastSavedLine(),
                busy: _saving,
                onTap: _saveProgress),
            tile(
                emoji: '⬇️',
                label: context.tr(
                    ref, 'student_download_my_data', 'Download my data'),
                busy: _submitting,
                onTap: _confirmExport),
            tile(
                emoji: '🗑️',
                label: context.tr(
                    ref, 'student_delete_my_account', 'Delete my account'),
                labelColor: MitraColors.crimson,
                busy: _submitting,
                onTap: _confirmDeletion),
          ]),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text(
            context.tr(ref, 'student_your_rights_under_the_digital_person',
                'Your rights under the Digital Personal Data Protection Act, 2023.'),
            style: TextStyle(
                fontFamily: 'Mukta',
                fontSize: 11,
                color: onSurface.withValues(alpha: 0.5)),
          ),
        ),
      ],
    );
  }
}
