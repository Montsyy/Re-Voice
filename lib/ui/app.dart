import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';

import '../app_info.dart';
import 'app_scope.dart';
import 'home_shell.dart';
import 'theme.dart';

class RevoiceApp extends StatefulWidget {
  const RevoiceApp({super.key, required this.services, this.themeMode = ThemeMode.system});

  final AppServices services;
  final ThemeMode themeMode;

  @override
  State<RevoiceApp> createState() => _RevoiceAppState();
}

class _RevoiceAppState extends State<RevoiceApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) => unawaited(widget.services.recorder.handleLifecycleChange(state)),
      onExitRequested: _onExitRequested,
    );
    unawaited(widget.services.recorder.initialize());
    unawaited(widget.services.transcription.initialize());
  }

  Future<AppExitResponse> _onExitRequested() async {
    await widget.services.shutdown();
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      services: widget.services,
      child: MaterialApp(
        title: kAppName,
        debugShowCheckedModeBanner: false,
        theme: buildRevoiceTheme(Brightness.light),
        darkTheme: buildRevoiceTheme(Brightness.dark),
        themeMode: widget.themeMode,
        home: const HomeShell(),
      ),
    );
  }
}

class EngineErrorApp extends StatelessWidget {
  const EngineErrorApp({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: kAppName,
      debugShowCheckedModeBanner: false,
      theme: buildRevoiceTheme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline_rounded, size: 56, color: RevoiceColors.record),
                  const SizedBox(height: 16),
                  const Text(
                    'Engine audio Revoice tidak dapat dijalankan',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  SelectableText(message, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  const Text(
                    'Pastikan library native (audio_engine.dll, libaudio_engine.so) ikut terpasang bersama aplikasi. '
                    'Lihat README bagian build untuk platform Anda.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
