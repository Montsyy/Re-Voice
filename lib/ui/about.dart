import 'package:material_ui/material_ui.dart';

import '../app_info.dart';

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 28});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(kAppLogoAsset, width: size, height: size, filterQuality: FilterQuality.medium);
  }
}

class AppTitle extends StatelessWidget {
  const AppTitle({super.key});

  @override
  Widget build(BuildContext context) {
    return const Row(mainAxisSize: MainAxisSize.min, children: [AppLogo(), SizedBox(width: 10), Text(kAppName)]);
  }
}

void showRevoiceAbout(BuildContext context) {
  showAboutDialog(
    context: context,
    applicationName: kAppName,
    applicationVersion: 'Versi $kAppVersion',
    applicationIcon: const AppLogo(size: 56),
    applicationLegalese: 'Perekam suara dengan efek Gain, Noise Gate, dan Compressor real-time.',
  );
}
