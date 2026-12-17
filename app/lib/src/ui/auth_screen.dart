import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state/app_state.dart';
import 'auth_layout.dart';
import 'strings/auth.dart';
import 'theme/theme.dart';

/// Where the sign-in flow is. Each step is one card of the form.
enum AuthStep {
  login,
  signupEmail,
  signupCode,
  signupAccount,
  resetEmail,
  resetCode,
  resetPassword,
}

/// The form fields a step can show. Used to point an inline error at the right field.
enum AuthField { email, code, username, password, repeat }

/// The text controllers of the auth form. The screen owns them; the view only reads and edits.
class AuthFields {
  final email = TextEditingController();
  final code = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  final password2 = TextEditingController();

  void dispose() {
    for (final c in [email, code, username, password, password2]) {
      c.dispose();
    }
  }
}

/// Sign in, sign up with an email code, and password reset. Logic lives here; the layout is in
/// [AuthView].
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, required this.app});
  final YapApp app;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _fields = AuthFields();
  AuthStep _step = AuthStep.login;
  String? _ticket;
  String? _error;
  AuthField? _errorField;
  String? _notice;
  bool _busy = false;

  YapApp get app => widget.app;

  @override
  void dispose() {
    _fields.dispose();
    super.dispose();
  }

  void _go(AuthStep step, {String? notice}) => setState(() {
    _step = step;
    _error = null;
    _errorField = null;
    _notice = notice;
  });

  /// A problem found before anything is sent. It is shown under the field it is about.
  void _invalid(AuthField field, String message) => setState(() {
    _errorField = field;
    _error = message;
  });

  /// Run an async action with a busy state and turn failures into an inline message.
  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
      _errorField = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = AuthStrings.somethingWentWrong(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  (AuthField, String)? _passwordProblem() {
    final p = _fields.password.text;
    if (p.length < PasswordLengthHint.minLength) {
      return (AuthField.password, AuthStrings.passwordNeedsMore);
    }
    if (p != _fields.password2.text) {
      return (AuthField.repeat, AuthStrings.passwordsDoNotMatch);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return AuthView(
      step: _step,
      fields: _fields,
      busy: _busy,
      serverUrl: app.serverUrl,
      appNotice: app.notice,
      notice: _notice,
      error: _error,
      errorField: _errorField,
      onStep: (step) => _go(step),
      onLogin: _login,
      onSendCode: _sendCode,
      onVerify: _verify,
      onSignup: _signup,
      onReset: _reset,
      onChangeServer: _changeServer,
    );
  }

  Future<void> _login() async {
    await _run(() => app.login(_fields.username.text, _fields.password.text));
    // Let the platform save the credentials it was typed into.
    TextInput.finishAutofillContext();
  }

  Future<void> _sendCode(String purpose) async {
    if (!_fields.email.text.contains('@')) {
      _invalid(AuthField.email, AuthStrings.invalidEmail);
      return;
    }
    final next = purpose == 'signup' ? AuthStep.signupCode : AuthStep.resetCode;
    await _run(() async {
      await app.requestCode(purpose, _fields.email.text);
      _fields.code.clear();
      _go(next);
    });
  }

  Future<void> _verify(String purpose) => _run(() async {
    _ticket = await app.verifyCode(
      purpose,
      _fields.email.text,
      _fields.code.text,
    );
    _fields.password.clear();
    _fields.password2.clear();
    _go(purpose == 'signup' ? AuthStep.signupAccount : AuthStep.resetPassword);
  });

  Future<void> _signup() async {
    final problem = _passwordProblem();
    if (problem != null) {
      _invalid(problem.$1, problem.$2);
      return;
    }
    await _run(
      () => app.finishSignup(
        ticket: _ticket!,
        username: _fields.username.text,
        password: _fields.password.text,
      ),
    );
    TextInput.finishAutofillContext();
  }

  Future<void> _reset() async {
    final problem = _passwordProblem();
    if (problem != null) {
      _invalid(problem.$1, problem.$2);
      return;
    }
    await _run(() async {
      final name = await app.finishReset(
        ticket: _ticket!,
        password: _fields.password.text,
      );
      _fields.username.text = name;
      _fields.password.clear();
      _go(AuthStep.login, notice: AuthStrings.passwordChanged);
    });
  }

  Future<void> _changeServer() async {
    final url = await showServerDialog(context, app.serverUrl);
    if (url == null) return;
    try {
      await app.setServerUrl(url);
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }
}

/// The auth card: every step of the sign-in flow, given its data and callbacks. Pumped directly
/// by the widget tests, so it needs no running app.
class AuthView extends StatefulWidget {
  const AuthView({
    super.key,
    required this.step,
    required this.fields,
    required this.busy,
    required this.serverUrl,
    required this.onStep,
    required this.onLogin,
    required this.onSendCode,
    required this.onVerify,
    required this.onSignup,
    required this.onReset,
    required this.onChangeServer,
    this.appNotice,
    this.notice,
    this.error,
    this.errorField,
  });

  final AuthStep step;
  final AuthFields fields;
  final bool busy;
  final String serverUrl;

  /// Set by the app (for example "This device was removed from your account").
  final String? appNotice;

  /// Set by this flow (for example "Password changed").
  final String? notice;

  /// A problem with the last action. With [errorField] it is shown under that field; without it,
  /// above the buttons.
  final String? error;
  final AuthField? errorField;

  final ValueChanged<AuthStep> onStep;
  final VoidCallback onLogin;

  /// Called with the email purpose: `signup` or `reset`.
  final ValueChanged<String> onSendCode;
  final ValueChanged<String> onVerify;
  final VoidCallback onSignup;
  final VoidCallback onReset;
  final VoidCallback onChangeServer;

  @override
  State<AuthView> createState() => _AuthViewState();
}

class _AuthViewState extends State<AuthView> {
  bool _showPassword = false;

  AuthFields get f => widget.fields;

  /// The purpose of the email code in this step: a new account, or a password reset.
  String get _purpose => switch (widget.step) {
    AuthStep.signupEmail ||
    AuthStep.signupCode ||
    AuthStep.signupAccount => 'signup',
    _ => 'reset',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showBanner = widget.error != null && widget.errorField == null;
    return AuthFrame(
      child: AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const YapWordmark(tagline: AuthStrings.tagline),
            const SizedBox(height: YapSpace.xl),
            const AuthGhostDemo(),
            const SizedBox(height: YapSpace.xl),
            if (widget.appNotice != null) ...[
              NoticeBanner(message: widget.appNotice!),
              const SizedBox(height: YapSpace.lg),
            ],
            ..._form(theme),
            if (widget.notice != null) ...[
              const SizedBox(height: YapSpace.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  widget.notice!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: context.yap.accent,
                  ),
                ),
              ),
            ],
            if (showBanner) ...[
              const SizedBox(height: YapSpace.md),
              InlineError(message: widget.error!),
            ],
            const SizedBox(height: YapSpace.xl),
            _ServerRow(
              serverUrl: widget.serverUrl,
              onPressed: widget.onChangeServer,
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _form(ThemeData theme) {
    switch (widget.step) {
      case AuthStep.login:
        return [
          _field(
            f.username,
            AuthStrings.username,
            AuthField.username,
            autofocus: true,
            hints: const [AutofillHints.username],
          ),
          _field(
            f.password,
            AuthStrings.password,
            AuthField.password,
            obscure: true,
            hints: const [AutofillHints.password],
            onSubmitted: (_) => widget.onLogin(),
          ),
          _primary(AuthStrings.logIn, widget.onLogin),
          _link(
            AuthStrings.forgotPassword,
            () => widget.onStep(AuthStep.resetEmail),
          ),
          _link(
            AuthStrings.createAccount,
            () => widget.onStep(AuthStep.signupEmail),
          ),
        ];
      case AuthStep.signupEmail:
        return [
          _heading(theme, AuthStrings.createYourAccount),
          _field(
            f.email,
            AuthStrings.emailAddress,
            AuthField.email,
            type: TextInputType.emailAddress,
            autofocus: true,
            hints: const [AutofillHints.email],
            helper: AuthStrings.emailHelp,
            onSubmitted: (_) => widget.onSendCode(_purpose),
          ),
          _primary(AuthStrings.sendCode, () => widget.onSendCode(_purpose)),
          _link(
            AuthStrings.alreadyHaveAccount,
            () => widget.onStep(AuthStep.login),
          ),
        ];
      case AuthStep.resetEmail:
        return [
          _heading(theme, AuthStrings.resetYourPassword),
          _field(
            f.email,
            AuthStrings.emailAddress,
            AuthField.email,
            type: TextInputType.emailAddress,
            autofocus: true,
            hints: const [AutofillHints.email],
            onSubmitted: (_) => widget.onSendCode(_purpose),
          ),
          _primary(AuthStrings.sendCode, () => widget.onSendCode(_purpose)),
          _link(AuthStrings.backToLogIn, () => widget.onStep(AuthStep.login)),
        ];
      case AuthStep.signupCode:
      case AuthStep.resetCode:
        return [
          _heading(theme, AuthStrings.checkYourEmail),
          Text(
            AuthStrings.codeSentTo(f.email.text.trim()),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: YapSpace.lg),
          _field(
            f.code,
            AuthStrings.verificationCode,
            AuthField.code,
            type: TextInputType.number,
            autofocus: true,
            onSubmitted: (_) => widget.onVerify(_purpose),
          ),
          _primary(AuthStrings.verify, () => widget.onVerify(_purpose)),
          _link(
            AuthStrings.useOtherEmail,
            () => widget.onStep(
              _purpose == 'signup' ? AuthStep.signupEmail : AuthStep.resetEmail,
            ),
          ),
        ];
      case AuthStep.signupAccount:
        return [
          _heading(theme, AuthStrings.chooseUsernameAndPassword),
          _field(
            f.username,
            AuthStrings.username,
            AuthField.username,
            autofocus: true,
            hints: const [AutofillHints.newUsername],
            helper: AuthStrings.usernameHelp,
          ),
          _field(
            f.password,
            AuthStrings.password,
            AuthField.password,
            obscure: true,
            hints: const [AutofillHints.newPassword],
            helper: AuthStrings.passwordHelp,
            lengthHint: true,
          ),
          _field(
            f.password2,
            AuthStrings.repeatPassword,
            AuthField.repeat,
            obscure: true,
            hints: const [AutofillHints.newPassword],
            onSubmitted: (_) => widget.onSignup(),
          ),
          _primary(AuthStrings.createAccountButton, widget.onSignup),
        ];
      case AuthStep.resetPassword:
        return [
          _heading(theme, AuthStrings.chooseNewPassword),
          Text(
            AuthStrings.messagesNotAffected,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: YapSpace.lg),
          _field(
            f.password,
            AuthStrings.newPassword,
            AuthField.password,
            obscure: true,
            autofocus: true,
            hints: const [AutofillHints.newPassword],
            helper: AuthStrings.passwordHelp,
            lengthHint: true,
          ),
          _field(
            f.password2,
            AuthStrings.repeatNewPassword,
            AuthField.repeat,
            obscure: true,
            hints: const [AutofillHints.newPassword],
            onSubmitted: (_) => widget.onReset(),
          ),
          _primary(AuthStrings.setNewPassword, widget.onReset),
        ];
    }
  }

  Widget _heading(ThemeData theme, String text) => Padding(
    padding: const EdgeInsets.only(top: YapSpace.sm, bottom: YapSpace.lg),
    child: Semantics(
      header: true,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.headlineSmall,
      ),
    ),
  );

  /// The one primary action of a step. The label stays in place while busy; a spinner sits
  /// beside it, so the button keeps its name for assistive technology.
  Widget _primary(String label, VoidCallback onPressed) => Padding(
    padding: const EdgeInsets.only(top: YapSpace.sm, bottom: YapSpace.xs),
    child: FilledButton(
      onPressed: widget.busy ? null : onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.busy) ...[
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: context.yap.onAccent,
              ),
            ),
            const SizedBox(width: YapSpace.sm),
          ],
          Flexible(child: Text(label, textAlign: TextAlign.center)),
        ],
      ),
    ),
  );

  Widget _link(String label, VoidCallback onPressed) => Align(
    child: TextButton(
      onPressed: widget.busy ? null : onPressed,
      child: Text(label),
    ),
  );

  Widget _field(
    TextEditingController c,
    String label,
    AuthField id, {
    bool obscure = false,
    TextInputType? type,
    ValueChanged<String>? onSubmitted,
    bool autofocus = false,
    String? helper,
    Iterable<String>? hints,
    bool lengthHint = false,
  }) {
    final errorHere = widget.errorField == id ? widget.error : null;
    final field = TextField(
      controller: c,
      autofocus: autofocus,
      obscureText: obscure && !_showPassword,
      keyboardType: type,
      autofillHints: hints,
      onSubmitted: onSubmitted,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: onSubmitted == null
          ? TextInputAction.next
          : TextInputAction.done,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 4,
        errorText: errorHere,
        suffixIcon: obscure
            ? IconButton(
                tooltip: _showPassword
                    ? AuthStrings.hidePassword
                    : AuthStrings.showPassword,
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(() => _showPassword = !_showPassword),
              )
            : null,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: YapSpace.lg),
      child: lengthHint
          ? ListenableBuilder(
              listenable: c,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  field,
                  const SizedBox(height: YapSpace.sm),
                  PasswordLengthHint(length: c.text.length),
                ],
              ),
            )
          : field,
    );
  }
}

/// Shows where the app sends its requests. Tapping it opens the server address dialog.
class _ServerRow extends StatelessWidget {
  const _ServerRow({required this.serverUrl, required this.onPressed});
  final String serverUrl;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(serverUrl)?.host ?? serverUrl;
    return Align(
      child: Tooltip(
        message: AuthStrings.changeServer,
        child: TextButton.icon(
          icon: const Icon(Icons.dns_outlined, size: 18),
          label: Text(host, overflow: TextOverflow.ellipsis),
          onPressed: onPressed,
        ),
      ),
    );
  }
}

/// The server address dialog. Returns the address the person typed, or null.
Future<String?> showServerDialog(BuildContext context, String current) async {
  final controller = TextEditingController(text: current);
  try {
    return await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text(AuthStrings.server),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: AuthStrings.serverAddress,
            hintText: AuthStrings.serverHint,
          ),
          onSubmitted: (_) => Navigator.pop(context, controller.text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text(AuthStrings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text(AuthStrings.useThisServer),
          ),
        ],
      ),
    );
  } finally {
    controller.dispose();
  }
}
