import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/background/background_sync.dart';
import 'core/config/app_config.dart';
import 'core/theme/app_theme.dart';
import 'data/services/auth_controller.dart';
import 'providers.dart';
import 'ui/screens/auth/auth_screen.dart';
import 'ui/screens/home/home_shell.dart';

/// Root widget. Opens the local database before first use, restores the saved
/// session, starts connectivity/sync monitoring, and swaps between the sign-in
/// screen and the signed-in shell.
class AgriConnectApp extends ConsumerStatefulWidget {
  const AgriConnectApp({super.key});

  @override
  ConsumerState<AgriConnectApp> createState() => _AgriConnectAppState();
}

class _AgriConnectAppState extends ConsumerState<AgriConnectApp> {
  AuthController? _auth;
  bool _bootstrapped = false;
  String? _bootstrapError;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final auth = ref.read(authControllerProvider);
    _auth = auth;
    auth.addListener(_onAuthChanged);
    try {
      await ref.read(localNotifierProvider).initialize();
      await auth.initialize();
      await initializeBackgroundSync();
      await ref.read(syncControllerProvider).start();
      ref.read(syncControllerProvider).setSignedIn(auth.isSignedIn);
      if (mounted) setState(() => _bootstrapped = true);
    } catch (e) {
      debugPrint('App initialization failed: $e');
      if (mounted) {
        setState(() {
          _bootstrapped = true;
          _bootstrapError = 'The app could not open its local storage. Close the app and try again.';
        });
      }
    }
  }

  void _onAuthChanged() {
    final auth = _auth;
    if (auth == null) return;
    ref.read(syncControllerProvider).setSignedIn(auth.isSignedIn);
  }

  @override
  void dispose() {
    _auth?.removeListener(_onAuthChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final status = auth.status;
    return MaterialApp(
      // Rebuilding the navigator on a session change closes any screens that
      // belonged to the previous account.
      key: ValueKey<AuthStatus>(status),
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: !_bootstrapped
          ? const _StartupScreen()
          : _bootstrapError != null
              ? _StartupErrorScreen(
                  message: _bootstrapError!,
                  onRetry: () {
                    setState(() {
                      _bootstrapped = false;
                      _bootstrapError = null;
                    });
                    _bootstrap();
                  },
                )
              : status == AuthStatus.signedOut
                  ? const AuthScreen()
                  : const HomeShell(),
    );
  }
}

class _StartupScreen extends StatelessWidget {
  const _StartupScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: AppColors.greenTint,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.eco_outlined, color: AppColors.green, size: 32),
            ),
            const SizedBox(height: 16),
            const Text(
              'AgriConnect AI',
              style: TextStyle(fontFamily: 'Inter', fontSize: 21, fontWeight: FontWeight.w700, color: AppColors.ink),
            ),
            const SizedBox(height: 6),
            const Text(
              'Opening your farm records…',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, color: AppColors.muted),
            ),
            const SizedBox(height: 18),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
          ],
        ),
      ),
    );
  }
}

class _StartupErrorScreen extends StatelessWidget {
  const _StartupErrorScreen({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.storage_outlined, size: 40, color: AppColors.muted),
              const SizedBox(height: 12),
              const Text(
                'Local storage is unavailable',
                textAlign: TextAlign.center,
                style: TextStyle(fontFamily: 'Inter', fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.ink),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ),
        ),
      ),
    );
  }
}
