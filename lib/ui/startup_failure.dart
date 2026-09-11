import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shown when the app cannot start.
///
/// Exists so a startup failure is readable on the device itself. The
/// alternative is the app closing the instant it opens, which gives the
/// user nothing to report and needs a cable and logcat to diagnose.
class StartupFailureApp extends StatelessWidget {
  const StartupFailureApp({super.key, required this.error, this.stack});

  final Object error;
  final StackTrace? stack;

  @override
  Widget build(BuildContext context) {
    final detail = '$error\n\n${stack ?? ''}'.trim();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        appBar: AppBar(title: const Text('MyTube could not start')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Something failed while starting up. The details below '
                'say what.',
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      detail,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => Clipboard.setData(ClipboardData(text: detail)),
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy the details'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
