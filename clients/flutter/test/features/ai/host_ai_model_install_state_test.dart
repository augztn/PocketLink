import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/storage/widgets/host_ai_model_manager_card.dart';

void main() {
  group('isVerifiedHostAiModelInstalled', () {
    const filename = 'SmolLM2-360M-Instruct-Q4_K_M.gguf';

    test('returns true only for a matching verified GGUF file', () {
      expect(
        isVerifiedHostAiModelInstalled([
          {'name': filename, 'valid_gguf': true},
        ], filename),
        isTrue,
      );
    });

    test('does not mark an invalid GGUF file as installed', () {
      expect(
        isVerifiedHostAiModelInstalled([
          {'name': filename, 'valid_gguf': false},
        ], filename),
        isFalse,
      );
    });

    test('does not mark an incomplete inventory entry as installed', () {
      expect(
        isVerifiedHostAiModelInstalled([
          {'name': filename},
        ], filename),
        isFalse,
      );
    });

    test('matches filenames without case sensitivity', () {
      expect(
        isVerifiedHostAiModelInstalled([
          {'name': filename.toLowerCase(), 'valid_gguf': true},
        ], filename),
        isTrue,
      );
    });
  });
  group('groupHostAiModelFiles', () {
    test('groups numbered duplicate downloads without discarding files', () {
      const base = 'SmolLM2-360M-Instruct-Q4_K_M';
      final models = List.generate(
        10,
        (index) => {
          'name': index == 0 ? '$base.gguf' : '$base ($index).gguf',
          'size_bytes': 270000000,
          'valid_gguf': true,
        },
      );

      final groups = groupHostAiModelFiles(models);

      expect(groups.keys, [base]);
      expect(groups[base], hasLength(10));
    });

    test('keeps different model families separate', () {
      final groups = groupHostAiModelFiles([
        {'name': 'model.gguf'},
        {'name': 'model (1).gguf'},
        {'name': 'another-model.gguf'},
      ]);

      expect(groups.keys, containsAll(['model', 'another-model']));
      expect(groups['model'], hasLength(2));
    });
  });

  group('formatHostAiModelSize', () {
    test('formats byte counts using readable decimal units', () {
      expect(formatHostAiModelSize(397808192), '398 MB');
      expect(formatHostAiModelSize(270590880), '271 MB');
      expect(formatHostAiModelSize(1110000000), '1.11 GB');
    });
  });

}
