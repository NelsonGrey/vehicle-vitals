import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Single logging entry point for the mobile app.
///
/// - [d] is diagnostic output (same behavior as `debugPrint`).
/// - [e] is for handled failures: it prints, and in release builds also
///   records a non-fatal error in Crashlytics so it is visible in production.
///   Ad-load noise should use [d], not [e].
class AppLog {
  const AppLog._();

  static void d(String message) => debugPrint(message);

  static void e(String message, [Object? error, StackTrace? stack]) {
    debugPrint(error == null ? message : '$message: $error');
    if (!kReleaseMode) return;
    try {
      FirebaseCrashlytics.instance.recordError(
        error ?? message,
        stack ?? StackTrace.current,
        reason: message,
      );
    } catch (_) {
      // Crashlytics unavailable (e.g. Firebase not initialized); never throw
      // from a logging call.
    }
  }
}
