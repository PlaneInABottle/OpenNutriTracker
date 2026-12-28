import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:opennutritracker/core/styles/app_palette.dart';
import 'package:opennutritracker/core/styles/dimens.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/locator.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/server_sync_bloc.dart';
import 'package:opennutritracker/features/settings/presentation/widgets/server_sync_dialog.dart';
import 'package:opennutritracker/features/settings/presentation/widgets/server_sync_failure_text.dart';
import 'package:opennutritracker/generated/l10n.dart';

/// Owns the [ServerSyncBloc] used by the Home "Update from server" chip
/// and presents its outcome above [child].
///
/// The chip lives inside HomePage's loaded subtree, which HomePage swaps
/// for a spinner on every reload (including the reload a successful sync
/// triggers). Keeping the bloc and the SnackBar/dialog listener here,
/// where MainScreen stays mounted, means feedback survives that swap and
/// there is only one chip bloc for the screen's lifetime.
class QuickServerSyncHost extends StatefulWidget {
  final Widget child;

  const QuickServerSyncHost({super.key, required this.child});

  @override
  State<QuickServerSyncHost> createState() => _QuickServerSyncHostState();
}

class _QuickServerSyncHostState extends State<QuickServerSyncHost> {
  final _bloc = locator<ServerSyncBloc>();
  bool _showingSetupDialog = false;

  @override
  void dispose() {
    if (!_bloc.isClosed) unawaited(_bloc.close());
    super.dispose();
  }

  void _showFeedback(BuildContext context, ServerSyncState state) {
    if (!mounted || !context.mounted) return;
    final s = S.of(context);
    if (state is ServerSyncSuccess) {
      final result = state.result;
      final text = result.upToDate
          ? s.serverSyncUpToDateLabel
          : (result.diaryApplied > 0 || result.diarySkipped > 0)
          ? s.serverSyncQuickDiaryLabel(
              result.diaryApplied,
              result.diarySkipped,
            )
          : s.serverSyncQuickUpdatedLabel;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    } else if (state is ServerSyncFailureState) {
      if (state.type == LibrarySyncFailureType.notConfigured) {
        if (_showingSetupDialog) return;
        _showingSetupDialog = true;
        showDialog<void>(
          context: context,
          builder: (_) => const ServerSyncDialog(),
        ).whenComplete(() => _showingSetupDialog = false);
      } else {
        final text = serverSyncFailureText(
          s,
          type: state.type,
          host: state.host,
          statusCode: state.statusCode,
        );
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(text)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider<ServerSyncBloc>.value(
      value: _bloc,
      child: BlocListener<ServerSyncBloc, ServerSyncState>(
        listenWhen: (previous, current) =>
            previous != current &&
            (current is ServerSyncSuccess || current is ServerSyncFailureState),
        listener: _showFeedback,
        child: widget.child,
      ),
    );
  }
}

/// One-tap "Update from server" chip on Home, next to the weight and
/// water chips. Runs the stored server sync immediately, with an in-chip
/// spinner and a concise SnackBar shown by [QuickServerSyncHost]. When
/// nothing is configured yet the host opens [ServerSyncDialog] so setup,
/// backup and full results stay in the Settings dialog.
class QuickServerSyncWidget extends StatelessWidget {
  const QuickServerSyncWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final palette = isDark ? AppPalette.dark : AppPalette.light;
    final accent = Theme.of(context).colorScheme.primary;
    final textTheme = Theme.of(context).textTheme;
    final bloc = context.read<ServerSyncBloc>();

    return BlocBuilder<ServerSyncBloc, ServerSyncState>(
      builder: (context, state) {
        final s = S.of(context);
        final isLoading = state is ServerSyncLoading;
        return Semantics(
          identifier: 'home-server-sync-chip',
          child: Material(
            color: Colors.transparent,
            borderRadius: Dimens.borderRadiusM,
            child: InkWell(
              borderRadius: Dimens.borderRadiusM,
              onTap: isLoading
                  ? null
                  : () => bloc.add(const ServerSyncQuickUpdateRequested()),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: Dimens.spacing12,
                  vertical: Dimens.spacing8,
                ),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: Dimens.borderRadiusM,
                  border: Border.all(
                    color: palette.border,
                    width: Dimens.hairline,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isLoading)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(Icons.cloud_sync_rounded, size: 18, color: accent),
                    const SizedBox(width: Dimens.spacing8),
                    Flexible(
                      child: Text(
                        isLoading
                            ? s.serverSyncUpdatingLabel
                            : s.serverSyncLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelLarge?.copyWith(
                          color: palette.textStrong,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
