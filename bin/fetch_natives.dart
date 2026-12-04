// Deprecated: litert_dart bundles its native libraries with a build hook
// (hook/build.dart) since 0.4.0, so there is nothing to fetch anymore.
//
// This executable only prints how to migrate, so scripts that still call
// `dart run litert_dart:fetch_natives` keep working. It will be removed in the
// next release.
import 'dart:io';

void main() {
  stdout.writeln(
    'litert_dart:fetch_natives is deprecated and does nothing.\n'
    '\n'
    'Since litert_dart 0.4.0 the build hook downloads the LiteRT-LM libraries\n'
    'on `dart run`, `dart test` and `dart build`, and bundles them with your\n'
    'app, so you can delete ./native/ and stop setting LITERTLM_LIB_DIR.\n'
    '\n'
    'To use your own libraries instead, see "Native libraries" in\n'
    'https://pub.dev/packages/litert_dart',
  );
}
