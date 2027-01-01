import 'package:material_ui/material_ui.dart';

class FloatingActions extends StatelessWidget {
  const FloatingActions({
    super.key,
    required this.action,
    required this.child,
    this.centered = false,
  });

  final Widget? action;
  final Widget child;
  final bool centered;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      child,
      if (action case final action?)
        Align(
          alignment: centered
              ? Alignment.bottomCenter
              : AlignmentDirectional.bottomEnd,
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.all(16),
            child: action,
          ),
        ),
    ],
  );
}

class FloatingActionPill extends StatelessWidget {
  const FloatingActionPill({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    elevation: 6,
    shape: const StadiumBorder(),
    child: Padding(
      padding: const EdgeInsets.all(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: children,
      ),
    ),
  );
}
