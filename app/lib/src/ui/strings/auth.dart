/// Copy for the sign-in, sign-up, password reset and startup screens.
///
/// Labels that end-to-end tests find by name (`Log in`, `Email address`, ...) must not change
/// without changing e2e/tests and app/test too.
abstract final class AuthStrings {
  // Startup
  static const starting = 'Starting Yappitron';
  static const startupFailed = 'Yappitron could not start';
  static const startupHelp =
      'Try opening Yappitron again. If it keeps happening, check the server address.';

  static const tagline = 'Private chat. See what they type, as they type it.';
  static const demoLine = 'Are you free tonight? I was thinking late.';

  // Log in
  static const logIn = 'Log in';
  static const username = 'Username';
  static const password = 'Password';
  static const forgotPassword = 'Forgot password?';
  static const createAccount = 'Create an account';
  static const wrongLogin = 'Wrong username or password';
  static const showPassword = 'Show password';
  static const hidePassword = 'Hide password';

  // Sign up: email
  static const createYourAccount = 'Create your account';
  static const emailAddress = 'Email address';
  static const emailHelp =
      'Only used to verify you and reset your password. The server never stores it.';
  static const sendCode = 'Send me a code';
  static const alreadyHaveAccount = 'I already have an account';
  static const invalidEmail = 'Enter a valid email address';

  // Sign up: code
  static const checkYourEmail = 'Check your email';
  static String codeSentTo(String email) => 'We sent a 6-digit code to $email.';
  static const verificationCode = 'Verification code';
  static const verify = 'Verify';
  static const useOtherEmail = 'Use a different email';

  // Sign up: account
  static const chooseUsernameAndPassword = 'Choose a username and password';
  static const usernameHelp =
      '3-24 letters, digits or underscores. Others find you by this.';
  static const passwordHelp =
      'At least 10 characters. It never leaves this device.';
  static const repeatPassword = 'Repeat password';
  static const createAccountButton = 'Create account';

  // Password strength (shown under the new password)
  static const passwordNeedsMore = 'Use at least 10 characters';
  static String passwordCharactersLeft(int n) =>
      n == 1 ? 'Add 1 more character.' : 'Add $n more characters.';
  static const passwordLongEnough = 'Long enough. Longer is harder to guess.';
  static const passwordsDoNotMatch = 'The passwords do not match';

  // Password reset
  static const resetYourPassword = 'Reset your password';
  static const backToLogIn = 'Back to log in';
  static const chooseNewPassword = 'Choose a new password';
  static const messagesNotAffected = 'Your messages and keys are not affected.';
  static const newPassword = 'New password';
  static const repeatNewPassword = 'Repeat new password';
  static const setNewPassword = 'Set new password';
  static const passwordChanged =
      'Password changed. Log in with your new password.';

  // Terms / EULA gate (Guideline 1.2)
  static const agreeTermsPrefix = 'I agree to the ';
  static const termsOfUse = 'Terms of Use';
  static const agreeTermsMiddle =
      ' (zero tolerance for objectionable content or abusive users; reports acted on within 24 hours) and ';
  static const privacyPolicy = 'Privacy Policy';
  static const agreeTermsSuffix = '.';
  static const agreeTermsFull =
      'I agree to the Terms of Use (zero tolerance for objectionable content or abusive users; reports acted on within 24 hours) and Privacy Policy.';
  static const acceptTermsRequired =
      'Please agree to the Terms of Use and Privacy Policy to continue.';

  // Server address
  static const server = 'Server';
  static const serverAddress = 'Server address';
  static const serverHint = 'https://chat.example.com';
  static const cancel = 'Cancel';
  static const useThisServer = 'Use this server';
  static const changeServer = 'Change server';

  static const somethingWentWrong =
      'Something went wrong. Check your connection and try again.';
}
