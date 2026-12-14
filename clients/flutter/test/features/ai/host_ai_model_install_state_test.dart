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
}
