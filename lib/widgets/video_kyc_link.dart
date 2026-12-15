import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Set the HTTPS Worker address at build time after deploying the workspace.
class VideoKycLink extends StatelessWidget {
  const VideoKycLink({super.key});

  static const _url = String.fromEnvironment('KYC_WEB_URL', defaultValue: 'https://kyc.bookpandit.app');

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(_url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return const SizedBox.shrink();
    }
    return ListTile(
      leading: const Icon(Icons.video_call_outlined),
      title: const Text('Video verification workspace'),
      subtitle: SelectableText(_url),
      trailing: IconButton(
        tooltip: 'Copy workspace link',
        icon: const Icon(Icons.copy),
        onPressed: () async {
          await Clipboard.setData(const ClipboardData(text: _url));
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Workspace link copied')),
            );
          }
        },
      ),
    );
  }
}
