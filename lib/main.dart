import 'package:material_ui/material_ui.dart';

import 'ffi/audio_bindings.dart';
import 'state/audio_export.dart';
import 'ui/app.dart';
import 'ui/app_scope.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final NativeAudioEngine engine;
  try {
    engine = NativeAudioEngine.open();
  } on EngineLoadException catch (error) {
    runApp(EngineErrorApp(message: error.message));
    return;
  }
  runApp(
    RevoiceApp(
      services: AppServices.create(engine: engine, converter: NativeAudioConverter(engine.libraryPath)),
    ),
  );
}
