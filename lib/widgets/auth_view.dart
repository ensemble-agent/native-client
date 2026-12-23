import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'spring_animations.dart';

class AuthView extends StatefulWidget {
  const AuthView({super.key, required this.controller});
  final AppController controller;

  @override
  State<AuthView> createState() => _AuthViewState();
}

class _AuthViewState extends State<AuthView> {
  late final TextEditingController _serverCtrl;
  final _identifierCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();

  bool _isRegister = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _serverCtrl = TextEditingController(
      text: widget.controller.serverUrl.isNotEmpty
          ? widget.controller.serverUrl
          : 'http://localhost:3001',
    );
    if (widget.controller.authStatus?.hasUsers == false) {
      _isRegister = true;
    }
  }

  @override
  void dispose() {
    _serverCtrl.dispose();
    _identifierCtrl.dispose();
    _usernameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final server = _serverCtrl.text.trim();
    if (server.isEmpty) {
      setState(() => _error = 'Please enter your Ensemble server URL.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      if (_isRegister) {
        await widget.controller.register(
          serverUrl: server,
          username: _usernameCtrl.text.trim(),
          email: _emailCtrl.text.trim(),
          password: _passwordCtrl.text,
        );
      } else {
        await widget.controller.login(
          serverUrl: server,
          identifier: _identifierCtrl.text.trim(),
          password: _passwordCtrl.text,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final authStatus = widget.controller.authStatus;
    final allowReg = authStatus?.allowRegistration ?? true;
    final hasUsers = authStatus?.hasUsers ?? true;

    return Scaffold(
      backgroundColor: t.bg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
            child: SpringEntrance(
              offsetY: 12,
              initialScale: 0.98,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 384),
                child: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: t.surface.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: t.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x30000000),
                        blurRadius: 32,
                        offset: Offset(0, 14),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const EnsembleAppBadge(size: 48),
                      const SizedBox(height: 12),
                      Text(
                        'ENSEMBLE',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.8,
                          color: t.textMuted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Many agents. One workspace.',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _isRegister ? 'Create your account' : 'Welcome back',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                          color: t.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        !hasUsers
                            ? 'The first account registered becomes the site Administrator.'
                            : 'Sign in to access your isolated workspace and models.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 22),
                      _LabeledInput(
                        label: 'Server URL',
                        controller: _serverCtrl,
                        hint: 'https://ensemble.example.com',
                        keyboardType: TextInputType.url,
                      ),
                      const SizedBox(height: 14),
                      if (_isRegister) ...[
                        _LabeledInput(
                          label: 'Username',
                          controller: _usernameCtrl,
                          hint: 'alex',
                        ),
                        const SizedBox(height: 14),
                        _LabeledInput(
                          label: 'Email',
                          controller: _emailCtrl,
                          hint: 'alex@example.com',
                          keyboardType: TextInputType.emailAddress,
                        ),
                      ] else
                        _LabeledInput(
                          label: 'Email or Username',
                          controller: _identifierCtrl,
                          hint: 'alex@example.com',
                        ),
                      const SizedBox(height: 14),
                      _LabeledInput(
                        label: 'Password',
                        controller: _passwordCtrl,
                        hint: 'Minimum 6 characters',
                        obscureText: true,
                        onSubmitted: (_) => _submit(),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x1AF43F5E),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: const Color(0x4DF43F5E),
                            ),
                          ),
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFFFB7185),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      SpringTapScale(
                        onTap: _submitting ? null : _submit,
                        child: Container(
                          width: double.infinity,
                          height: 44,
                          decoration: BoxDecoration(
                            color: t.text.withValues(alpha: _submitting ? 0.5 : 1),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_submitting) ...[
                                SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: t.bg,
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Text(
                                _isRegister ? 'Create Account' : 'Sign In',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: t.bg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (allowReg || !hasUsers) ...[
                        const SizedBox(height: 16),
                        if (!_isRegister)
                          TextButton(
                            onPressed: () => setState(() {
                              _error = null;
                              _isRegister = true;
                            }),
                            child: Text(
                              "Don't have an account? Sign up",
                              style: TextStyle(
                                fontSize: 12,
                                color: t.textSecondary,
                              ),
                            ),
                          )
                        else if (hasUsers)
                          TextButton(
                            onPressed: () => setState(() {
                              _error = null;
                              _isRegister = false;
                            }),
                            child: Text(
                              'Already have an account? Sign in',
                              style: TextStyle(
                                fontSize: 12,
                                color: t.textSecondary,
                              ),
                            ),
                          ),
                      ],
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            LucideIcons.shieldCheck,
                            size: 14,
                            color: t.textMuted,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Isolated per-chat containers & strict data separation',
                              style: TextStyle(
                                fontSize: 11,
                                color: t.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        'Inspired by T3 Code & LibreChat',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: t.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LabeledInput extends StatelessWidget {
  const _LabeledInput({
    required this.label,
    required this.controller,
    required this.hint,
    this.obscureText = false,
    this.keyboardType,
    this.onSubmitted,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final bool obscureText;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: t.textSecondary,
            ),
          ),
        ),
        TextField(
          controller: controller,
          obscureText: obscureText,
          keyboardType: keyboardType,
          onSubmitted: onSubmitted,
          style: TextStyle(fontSize: 14, color: t.text),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: t.textMuted),
            filled: true,
            fillColor: t.bg,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 11,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: t.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: t.textMuted),
            ),
          ),
        ),
      ],
    );
  }
}
