import 'package:material_ui/material_ui.dart';

import '../../core/widgets/glass_primitives.dart';

Future<String?> showFileBrowserNameDialog({
  required BuildContext context,
  required String title,
  String initial = '',
}) async {
  final controller = TextEditingController(text: initial);
  try {
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => GlassDialog(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(dialogContext).textTheme.titleLarge),
            const SizedBox(height: 18),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Name'),
              onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (result == null || result.trim().isEmpty) return null;
    return result.trim();
  } finally {
    controller.dispose();
  }
}

Future<bool> confirmFileBrowserDelete({
  required BuildContext context,
  required String itemName,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => GlassDialog(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Delete item?', style: Theme.of(dialogContext).textTheme.titleLarge),
          const SizedBox(height: 12),
          Text('Delete "$itemName"? Folders must be empty.'),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  return confirmed == true;
}

Future<void> showFileBrowserDetails({
  required BuildContext context,
  required String name,
  required String path,
  required String storage,
  required String size,
  required String modified,
  required bool isDirectory,
}) async {
  final parsedModified = DateTime.tryParse(modified)?.toLocal();
  final modifiedLabel = parsedModified == null
      ? (modified.isEmpty ? 'Unavailable' : modified)
      : MaterialLocalizations.of(context).formatFullDate(parsedModified);
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => GlassDialog(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: Theme.of(dialogContext).textTheme.titleLarge),
          const SizedBox(height: 16),
          _FileDetailRow(label: 'Type', value: isDirectory ? 'Folder' : 'File'),
          _FileDetailRow(label: 'Size', value: isDirectory ? '—' : size),
          _FileDetailRow(label: 'Modified', value: modifiedLabel),
          _FileDetailRow(label: 'Storage', value: storage),
          const SizedBox(height: 10),
          const Text('Location', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          SelectableText(path, style: Theme.of(dialogContext).textTheme.bodySmall),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _FileDetailRow extends StatelessWidget {
  const _FileDetailRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 82, child: Text(label, style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ))),
      Expanded(child: Text(value)),
    ]),
  );
}
