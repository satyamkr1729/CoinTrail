import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'workspace.dart';

class OriginalEmail extends StatefulWidget {
  const OriginalEmail({
    super.key,
    required this.transaction,
    required this.readBody,
  });

  final SavedTransaction transaction;
  final Future<String?> Function() readBody;

  @override
  State<OriginalEmail> createState() => _OriginalEmailState();
}

class _OriginalEmailState extends State<OriginalEmail>
    with AutomaticKeepAliveClientMixin {
  Future<String?>? _body;

  @override
  bool get wantKeepAlive => true;

  Future<String?> _loadBody() async {
    try {
      return await widget.readBody();
    } catch (error, stack) {
      AppLog.error('transaction.email_load_failed', error, stack);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final colors = Theme.of(context).colorScheme;
    const labelStyle = TextStyle(fontWeight: FontWeight.w600);
    final valueStyle = TextStyle(color: colors.onSurfaceVariant);
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)),
    );
    final sender = widget.transaction.sender;
    final subject = widget.transaction.subject;

    return ExpansionTile(
      title: const Text('Original Email'),
      backgroundColor: colors.surfaceContainer,
      collapsedBackgroundColor: colors.surfaceContainer,
      shape: shape,
      collapsedShape: shape,
      clipBehavior: Clip.antiAlias,
      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectableText.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Sender: ', style: labelStyle),
              TextSpan(
                text: sender.isEmpty ? 'Unknown sender' : sender,
                style: valueStyle,
              ),
            ],
          ),
        ),
        SelectableText.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Subject: ', style: labelStyle),
              TextSpan(
                text: subject.isEmpty ? '(No subject)' : subject,
                style: valueStyle,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const SelectableText('Message Body:', style: labelStyle),
        const SizedBox(height: 16),
        // Built only while the tile is expanded, which defers the load.
        Builder(
          builder: (_) => FutureBuilder<String?>(
            future: _body ??= _loadBody(),
            builder: (context, state) {
              if (state.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator(
                  semanticsLabel: 'Loading email body',
                );
              }
              if (state.hasError) {
                return const Text('Email body could not be loaded.');
              }
              final body = state.data;
              if (body == null) {
                return const Text('Email body unavailable.');
              }
              if (body.trim().isEmpty) {
                return const Text('This message has no readable text.');
              }
              return SelectableText(body, style: valueStyle);
            },
          ),
        ),
      ],
    );
  }
}
