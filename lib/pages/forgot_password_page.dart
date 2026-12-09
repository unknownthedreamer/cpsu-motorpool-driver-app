import 'dart:async';

import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_notification.dart';
import '../widgets/interaction_loading_overlay.dart';

class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({super.key});

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  late final AnimationController _enterController;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;
  bool _isLoading = false;
  bool _submitted = false;
  final _retryUntil = <String, DateTime>{};
  Timer? _clock;
  String get _email => _emailController.text.trim().toLowerCase();
  int get _remaining {
    final until = _retryUntil[_email];
    if (until == null) return 0;
    return (until.difference(DateTime.now()).inMilliseconds / 1000)
        .ceil()
        .clamp(0, 86400);
  }

  void _setCooldown(String email, int seconds) {
    if (seconds <= 0) return;
    _retryUntil[email] = DateTime.now().add(Duration(seconds: seconds));
    _clock ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(
        () =>
            _retryUntil.removeWhere((_, time) => !time.isAfter(DateTime.now())),
      );
      if (_retryUntil.isEmpty) {
        _clock?.cancel();
        _clock = null;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _enterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _fade = CurvedAnimation(parent: _enterController, curve: Curves.easeOut);
    _slide = Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero)
        .animate(
          CurvedAnimation(parent: _enterController, curve: Curves.easeOutCubic),
        );
    _enterController.forward();
  }

  @override
  void dispose() {
    _clock?.cancel();
    _enterController.dispose();
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isLoading || _remaining > 0 || !_formKey.currentState!.validate()) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isLoading = true;
      _submitted = false;
    });

    final email = _email;
    try {
      final delay = await AuthService.requestPasswordReset(email);
      if (!mounted) return;
      setState(() {
        _setCooldown(email, delay);
        _submitted = _email == email;
      });
    } on PasswordResetCooldown catch (error) {
      if (mounted) setState(() => _setCooldown(email, error.seconds));
    } on AuthException catch (error) {
      if (mounted) {
        AppNotification.showMessage(error.message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        AppNotification.showMessage(
          'Unable to send the request. Check your connection and try again.',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: _remaining > 0
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Try again in $_remaining seconds',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : null,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppColors.brandDeep,
                  AppColors.primaryDark,
                  AppColors.primary,
                ],
              ),
            ),
          ),
          SafeArea(
            child: FadeTransition(
              opacity: _fade,
              child: SlideTransition(
                position: _slide,
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(22),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.97),
                          borderRadius: BorderRadius.circular(22),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.brandDeep.withValues(alpha: 0.2),
                              blurRadius: 34,
                              offset: const Offset(0, 16),
                            ),
                          ],
                        ),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              IconButton(
                                onPressed: () => Navigator.pop(context),
                                tooltip: 'Back to login',
                                icon: const Icon(Icons.arrow_back_rounded),
                                style: IconButton.styleFrom(
                                  foregroundColor: AppColors.primaryDark,
                                ),
                              ),
                              const SizedBox(height: 8),
                              const Icon(
                                Icons.lock_reset_rounded,
                                color: AppColors.primary,
                                size: 38,
                              ),
                              const SizedBox(height: 14),
                              Text(
                                'Forgot password?',
                                style: AppTypography.displayTitle(
                                  color: const Color(0xFF1F2933),
                                  fontSize: 24,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Enter the email address linked to your driver account. If it is registered, we will send reset instructions.',
                                style: AppTypography.bodyStyle(
                                  color: const Color(0xFF6B7280),
                                  height: 1.45,
                                ),
                              ),
                              const SizedBox(height: 22),
                              Text(
                                'Email',
                                style: AppTypography.bodyStyle(
                                  color: const Color(0xFF1F2933),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 8),
                              TextFormField(
                                controller: _emailController,
                                onChanged: (_) =>
                                    setState(() => _submitted = false),
                                keyboardType: TextInputType.emailAddress,
                                textInputAction: TextInputAction.done,
                                autofillHints: const [AutofillHints.email],
                                onFieldSubmitted: (_) => _submit(),
                                decoration: InputDecoration(
                                  hintText: 'name@cpsu.edu.ph',
                                  prefixIcon: const Icon(
                                    Icons.mail_outline_rounded,
                                  ),
                                  filled: true,
                                  fillColor: const Color(0xFFFAFBFC),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: AppColors.border,
                                    ),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: AppColors.border,
                                    ),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: AppColors.primary,
                                      width: 1.6,
                                    ),
                                  ),
                                ),
                                validator: (value) {
                                  final email = value?.trim() ?? '';
                                  if (email.isEmpty) return 'Enter your email.';
                                  if (!RegExp(
                                    r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                                  ).hasMatch(email)) {
                                    return 'Enter a valid email address.';
                                  }
                                  return null;
                                },
                              ),
                              const SizedBox(height: 20),
                              if (_submitted) ...[
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEAF6EE),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: AppColors.primary.withValues(
                                        alpha: 0.3,
                                      ),
                                      width: 1,
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary,
                                          shape: BoxShape.circle,
                                        ),
                                        child: const Icon(
                                          Icons.check_rounded,
                                          color: Colors.white,
                                          size: 18,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Email sent!',
                                              style: AppTypography.bodyStyle(
                                                color: AppColors.brandDeep,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              'If an account exists with this email, you will receive password reset instructions. Check your inbox and spam folder.',
                                              style: AppTypography.bodyStyle(
                                                color: AppColors.brandDeep,
                                                fontSize: 13,
                                                height: 1.4,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),
                              ],
                              SizedBox(
                                width: double.infinity,
                                height: 50,
                                child: ElevatedButton(
                                  onPressed: _isLoading || _remaining > 0
                                      ? null
                                      : _submit,
                                  child: Text(
                                    _submitted
                                        ? 'Send another link'
                                        : 'Send Reset Link',
                                    style: AppTypography.buttonLabel(
                                      color: Colors.white,
                                    ),
                                  ),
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
            ),
          ),
          if (_isLoading)
            const InteractionLoadingOverlay(
              message: 'Sending reset instructions...',
            ),
        ],
      ),
    );
  }
}
