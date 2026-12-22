import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../providers.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _region = TextEditingController();
  bool _register = false;
  bool _obscure = true;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _region.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final auth = ref.read(authControllerProvider);
    if (auth.busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    FocusScope.of(context).unfocus();
    final ok = _register
        ? await auth.register(
            fullName: _name.text,
            email: _email.text,
            password: _password.text,
            region: _region.text,
          )
        : await auth.login(email: _email.text, password: _password.text);
    if (!ok && mounted) {
      // Error is rendered inline from the controller below.
      setState(() {});
    }
  }

  void _switchMode(bool register) {
    if (_register == register) return;
    ref.read(authControllerProvider).clearError();
    setState(() {
      _register = register;
    });
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: AppColors.greenTint,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.eco_outlined, color: AppColors.green, size: 26),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'AgriConnect AI',
                            style: TextStyle(
                              fontFamily: 'Inter',
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                              color: AppColors.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    Text(
                      _register ? 'Create your account' : 'Sign in to your farm records',
                      style: const TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Your records are saved on this device first, so you can keep working without a signal. '
                      'Signing in and first-time account setup need an internet connection.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5, color: AppColors.muted),
                    ),
                    const SizedBox(height: 20),
                    _ModeTabs(register: _register, onChanged: _switchMode),
                    const SizedBox(height: 20),
                    if (_register) ...[
                      AppTextField(
                        controller: _name,
                        label: 'Full name',
                        hint: 'e.g. Maria Santos',
                        textInputAction: TextInputAction.next,
                        textCapitalization: TextCapitalization.words,
                        autofillHints: const [AutofillHints.name],
                        validator: validateFullName,
                      ),
                      const SizedBox(height: 14),
                    ],
                    AppTextField(
                      controller: _email,
                      label: 'Email address',
                      hint: 'name@example.com',
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.email],
                      validator: validateEmail,
                    ),
                    const SizedBox(height: 14),
                    AppTextField(
                      controller: _password,
                      label: 'Password',
                      helper: _register ? 'Use at least 8 characters.' : null,
                      obscureText: _obscure,
                      textInputAction: _register ? TextInputAction.next : TextInputAction.done,
                      autofillHints: _register
                          ? const [AutofillHints.newPassword]
                          : const [AutofillHints.password],
                      validator: _register ? validateNewPassword : validateLoginPassword,
                      onFieldSubmitted: (_) {
                        if (!_register) _submit();
                      },
                      suffixIcon: IconButton(
                        tooltip: _obscure ? 'Show password' : 'Hide password',
                        icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                    if (_register) ...[
                      const SizedBox(height: 14),
                      AppTextField(
                        controller: _region,
                        label: 'Region or province (optional)',
                        hint: 'e.g. Laguna',
                        textInputAction: TextInputAction.done,
                        textCapitalization: TextCapitalization.words,
                        validator: (v) => validateOptionalMaxLength(v, label: 'Region', maxLength: 100),
                        onFieldSubmitted: (_) => _submit(),
                      ),
                    ],
                    if (auth.error != null) ...[
                      const SizedBox(height: 16),
                      InlineNotice(
                        tone: NoticeTone.error,
                        title: 'Could not continue',
                        message: auth.error!,
                      ),
                    ],
                    const SizedBox(height: 20),
                    PrimaryButton(
                      label: _register ? 'Create account' : 'Sign in',
                      loading: auth.busy,
                      onPressed: _submit,
                    ),
                    const SizedBox(height: 10),
                    if (!_register)
                      TextButton(
                        onPressed: auth.busy ? null : () => _switchMode(true),
                        child: const Text('New to AgriConnect? Create an account'),
                      ),
                    if (_register)
                      TextButton(
                        onPressed: auth.busy ? null : () => _switchMode(false),
                        child: const Text('Already have an account? Sign in'),
                      ),
                    const SizedBox(height: 8),
                    const Text(
                      'Use your own account details. Farm records stay on this device until you sync them to your account.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontFamily: 'Inter', fontSize: 12, height: 1.45, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeTabs extends StatelessWidget {
  const _ModeTabs({required this.register, required this.onChanged});

  final bool register;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.subtleFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: _TabButton(
              label: 'Sign in',
              selected: !register,
              onTap: () => onChanged(false),
            ),
          ),
          Expanded(
            child: _TabButton(
              label: 'Create account',
              selected: register,
              onTap: () => onChanged(true),
            ),
          ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: selected ? Border.all(color: AppColors.line) : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppColors.greenDark : AppColors.muted,
            ),
          ),
        ),
      ),
    );
  }
}
