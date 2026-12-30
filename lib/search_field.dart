import 'package:material_ui/material_ui.dart';

class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.controller,
    required this.hintText,
    required this.clearTooltip,
    required this.onChanged,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String hintText;
  final String clearTooltip;
  final ValueChanged<String> onChanged;
  final bool enabled;

  static const _border = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(24)),
  );
  static final _idleBorder = _border.copyWith(borderSide: BorderSide.none);

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: enabled,
    textInputAction: TextInputAction.search,
    onChanged: onChanged,
    onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
    decoration: InputDecoration(
      border: _border,
      enabledBorder: _idleBorder,
      disabledBorder: _idleBorder,
      hintText: hintText,
      filled: true,
      fillColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      isDense: true,
      prefixIcon: const Icon(Icons.search, size: 20),
      suffixIcon: controller.text.isEmpty
          ? null
          : IconButton(
              tooltip: clearTooltip,
              icon: const Icon(Icons.close, size: 20),
              onPressed: () {
                controller.clear();
                onChanged('');
              },
            ),
    ),
  );
}
