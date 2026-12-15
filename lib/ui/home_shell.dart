import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../app_info.dart';
import '../state/recorder_controller.dart';
import 'about.dart';
import 'app_scope.dart';
import 'recorder_page.dart';
import 'recordings_page.dart';
import 'settings_sheet.dart';
import 'theme.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  static const double railBreakpoint = 720;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  AppServices? _services;
  StreamSubscription<RecorderEvent>? _events;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = AppScope.of(context);
    if (!identical(services, _services)) {
      _events?.cancel();
      _services = services;
      _events = services.recorder.events.listen(_showEvent);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _events?.cancel();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    final services = _services;
    if (services == null) {
      return;
    }
    services.recorder.poll();
    services.playback.poll();
  }

  void _showEvent(RecorderEvent event) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final scheme = Theme.of(context).colorScheme;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(event.message),
        backgroundColor: event.kind == RecorderEventKind.error ? scheme.error : null,
        duration: Duration(seconds: event.kind == RecorderEventKind.error ? 6 : 4),
        action: event.recording != null && _index != 1
            ? SnackBarAction(label: 'Lihat', onPressed: () => setState(() => _index = 1))
            : null,
      ),
    );
  }

  void _select(int index) => setState(() => _index = index);

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final recorder = services.recorder;
    final pages = IndexedStack(index: _index, children: const [RecorderPage(), RecordingsPage()]);
    final appBar = AppBar(
      title: const AppTitle(),
      actions: [
        ListenableBuilder(
          listenable: recorder,
          builder: (context, _) => IconButton(
            key: const Key('input-toggle'),
            tooltip: recorder.isInputActive ? 'Matikan input mikrofon' : 'Aktifkan input mikrofon',
            isSelected: recorder.isInputActive,
            onPressed: recorder.isRecording || recorder.isBusy || !recorder.isInitialized
                ? null
                : () => recorder.setInputEnabled(!recorder.isInputActive),
            icon: const Icon(Icons.mic_off_outlined),
            selectedIcon: const Icon(Icons.mic_rounded),
          ),
        ),
        IconButton(
          key: const Key('settings-button'),
          tooltip: 'Pengaturan rekaman',
          onPressed: () => showRecordingSettingsSheet(context),
          icon: const Icon(Icons.settings_outlined),
        ),
        IconButton(
          key: const Key('about-button'),
          tooltip: 'Tentang $kAppName',
          onPressed: () => showRevoiceAbout(context),
          icon: const Icon(Icons.info_outline_rounded),
        ),
        const SizedBox(width: 8),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= HomeShell.railBreakpoint;
        final recordIcon = ListenableBuilder(
          listenable: recorder,
          builder: (context, _) => Badge(
            isLabelVisible: recorder.isRecording,
            backgroundColor: RevoiceColors.record,
            smallSize: 10,
            child: const Icon(Icons.mic_none_rounded),
          ),
        );
        if (wide) {
          return Scaffold(
            appBar: appBar,
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    NavigationRailDestination(icon: recordIcon, label: const Text('Rekam')),
                    const NavigationRailDestination(
                      icon: Icon(Icons.library_music_outlined),
                      selectedIcon: Icon(Icons.library_music_rounded),
                      label: Text('Rekaman'),
                    ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: pages),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: appBar,
          body: pages,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _select,
            destinations: [
              NavigationDestination(icon: recordIcon, label: 'Rekam'),
              const NavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music_rounded),
                label: 'Rekaman',
              ),
            ],
          ),
        );
      },
    );
  }
}
