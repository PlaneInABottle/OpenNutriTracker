import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:opennutritracker/core/utils/library_sync_client.dart';
import 'package:opennutritracker/core/utils/library_sync_defaults.dart';
import 'package:opennutritracker/core/utils/library_sync_credentials.dart';
import 'package:opennutritracker/core/utils/locator.dart';
import 'package:opennutritracker/features/settings/presentation/bloc/server_sync_bloc.dart';
import 'package:opennutritracker/generated/l10n.dart';

/// Configures server sync and runs it on demand.
///
/// The endpoint field starts empty — there is no compiled-in server;
/// the expected format is shown as a hint — and shows the stored
/// address once the configuration loads. The token is write-only: the
/// field always starts empty, a saved token is reported as present
/// rather than shown, and leaving the field blank keeps the saved
/// token. Saving stores address and token in secure storage;
/// "Update now" saves what is typed and then syncs with it.
class ServerSyncDialog extends StatefulWidget {
  const ServerSyncDialog({super.key});

  @override
  State<ServerSyncDialog> createState() => _ServerSyncDialogState();
}

class _ServerSyncDialogState extends State<ServerSyncDialog> {
  final _bloc = locator<ServerSyncBloc>();
  // Starts empty ([kDefaultLibrarySyncEndpoint] is empty on purpose);
  // the stored address, when there is one, fills it once loaded.
  final _endpointController = TextEditingController(
    text: kDefaultLibrarySyncEndpoint,
  );
  final _tokenController = TextEditingController();
  String? _endpointError;
  bool _endpointLoaded = false;

  @override
  void initState() {
    super.initState();
    _bloc.add(const ServerSyncLoadRequested());
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  /// Seeds the endpoint field once, from the stored configuration. After
  /// that the field is the user's: a reload must not overwrite typing.
  void _seedEndpoint(ServerSyncInfo info) {
    if (_endpointLoaded) return;
    _endpointLoaded = true;
    _endpointController.text = info.endpoint;
  }

  bool _validateEndpoint(S s) {
    final valid =
        LibrarySyncCredentials.normalizeEndpoint(_endpointController.text) !=
        null;
    setState(() {
      _endpointError = valid ? null : s.serverSyncInvalidEndpointLabel;
    });
    return valid;
  }

  void _save(S s) {
    if (!_validateEndpoint(s)) return;
    _bloc.add(
      ServerSyncSaveRequested(
        endpoint: _endpointController.text,
        token: _tokenController.text,
      ),
    );
    _tokenController.clear();
  }

  void _updateNow(S s) {
    if (!_validateEndpoint(s)) return;
    _bloc.add(
      ServerSyncNowRequested(
        endpoint: _endpointController.text,
        token: _tokenController.text,
      ),
    );
    _tokenController.clear();
  }

  ServerSyncInfo? _infoOf(ServerSyncState state) {
    if (state is ServerSyncLoading) return state.info;
    if (state is ServerSyncLoaded) return state.info;
    if (state is ServerSyncSuccess) return state.info;
    if (state is ServerSyncBackupSuccess) return state.info;
    if (state is ServerSyncFailureState) return state.info;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return AlertDialog(
      title: Text(
        s.serverSyncTitle,
        overflow: TextOverflow.ellipsis,
        maxLines: 2,
      ),
      content: BlocBuilder<ServerSyncBloc, ServerSyncState>(
        bloc: _bloc,
        builder: (context, state) {
          final info = _infoOf(state);
          if (info != null) _seedEndpoint(info);
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.serverSyncDescription),
                const SizedBox(height: 16),
                Semantics(
                  identifier: 'server-sync-endpoint-field',
                  child: TextField(
                    controller: _endpointController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) {
                      if (_endpointError != null) {
                        setState(() => _endpointError = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: s.serverSyncEndpointLabel,
                      hintText: 'https://your-server.example:8449',
                      errorText: _endpointError,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Semantics(
                  identifier: 'server-sync-token-field',
                  child: TextField(
                    controller: _tokenController,
                    autocorrect: false,
                    enableSuggestions: false,
                    obscureText: true,
                    // No autofill for a credential: it is pasted or typed,
                    // never offered by the platform. Pasting stays easy.
                    autofillHints: const [],
                    decoration: InputDecoration(
                      labelText: s.serverSyncTokenLabel,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  s.serverSyncTokenHintLabel,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (info?.hasToken ?? false) ...[
                  const SizedBox(height: 8),
                  Text(
                    s.serverSyncTokenSavedLabel,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                _statusRow(context, state, info),
                const SizedBox(height: 16),
                Semantics(
                  identifier: 'server-sync-backup',
                  child: OutlinedButton(
                    onPressed: state is ServerSyncLoading
                        ? null
                        : () => _bloc.add(const ServerSyncBackupRequested()),
                    child: Text(s.serverSyncBackupAction),
                  ),
                ),
              ],
            ),
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.dialogCancelLabel),
        ),
        Semantics(
          identifier: 'server-sync-save',
          child: TextButton(
            onPressed: () => _save(s),
            child: Text(s.serverSyncSaveAction),
          ),
        ),
        Semantics(
          identifier: 'server-sync-now',
          child: FilledButton(
            onPressed: () => _updateNow(s),
            child: Text(s.serverSyncUpdateNowAction),
          ),
        ),
      ],
    );
  }

  Widget _statusRow(
    BuildContext context,
    ServerSyncState state,
    ServerSyncInfo? info,
  ) {
    final s = S.of(context);
    final theme = Theme.of(context);
    final rows = <Widget>[];

    if (info != null) {
      rows.add(
        Text(
          info.lastSyncedAt == null
              ? s.serverSyncNeverSyncedLabel
              : s.serverSyncLastSyncedLabel(
                  _formatDate(context, info.lastSyncedAt!),
                ),
          style: theme.textTheme.bodySmall,
        ),
      );
      if (info.libraryVersion != null) {
        rows.add(
          Text(
            s.serverSyncLibraryVersionLabel(info.libraryVersion!),
            style: theme.textTheme.bodySmall,
          ),
        );
      }
    }

    if (state is ServerSyncLoading) {
      rows.add(const SizedBox(height: 12));
      rows.add(const LinearProgressIndicator());
    } else if (state is ServerSyncLoaded && state.justSaved) {
      rows.add(const SizedBox(height: 12));
      rows.add(_iconLine(context, Icons.check_circle, s.serverSyncSavedLabel));
    } else if (state is ServerSyncSuccess) {
      rows.add(const SizedBox(height: 12));
      final result = state.result;
      rows.add(
        _iconLine(
          context,
          Icons.check_circle,
          result.upToDate
              ? s.serverSyncUpToDateLabel
              : s.serverSyncResultLabel(
                  result.createdMeals,
                  result.updatedMeals,
                  result.createdRecipes,
                  result.updatedRecipes,
                  result.skippedRows,
                  result.photosApplied,
                  result.photosSkipped,
                  result.microsApplied,
                  result.favouritesApplied,
                  result.favouritesSkipped,
                  result.templatesApplied,
                ),
        ),
      );
    } else if (state is ServerSyncBackupSuccess) {
      rows.add(const SizedBox(height: 12));
      rows.add(
        _iconLine(
          context,
          Icons.check_circle,
          s.serverSyncBackupSuccessLabel(state.storedName),
        ),
      );
    } else if (state is ServerSyncFailureState) {
      rows.add(const SizedBox(height: 12));
      rows.add(
        _iconLine(
          context,
          Icons.error,
          _failureText(s, state),
          color: theme.colorScheme.error,
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows);
  }

  Widget _iconLine(
    BuildContext context,
    IconData icon,
    String text, {
    Color? color,
  }) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color ?? theme.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    );
  }

  String _formatDate(BuildContext context, DateTime date) {
    final localeTag = Localizations.localeOf(context).toLanguageTag();
    return DateFormat.yMMMd(localeTag).add_Hm().format(date);
  }

  /// The dialog's words for a failure. Host and status only — the same
  /// rule [LibrarySyncFailure] itself follows.
  String _failureText(S s, ServerSyncFailureState state) {
    final host = state.host ?? 'server';
    return switch (state.type) {
      LibrarySyncFailureType.notConfigured =>
        s.serverSyncFailureNotConfiguredLabel,
      LibrarySyncFailureType.unreachable => s.serverSyncFailureUnreachableLabel(
        host,
      ),
      LibrarySyncFailureType.unauthorized =>
        s.serverSyncFailureUnauthorizedLabel(host),
      LibrarySyncFailureType.notFound => s.serverSyncFailureNotFoundLabel(host),
      LibrarySyncFailureType.serverError => s.serverSyncFailureServerErrorLabel(
        host,
        state.statusCode?.toString() ?? '-',
      ),
      LibrarySyncFailureType.badPayload => s.serverSyncFailureBadPayloadLabel(
        host,
      ),
      LibrarySyncFailureType.checksumMismatch =>
        s.serverSyncFailureChecksumMismatchLabel(host),
    };
  }
}
