import 'package:logger/logger.dart';

/// Shared app logger. Always logs at info level (including release) so we
/// can triage issues via `adb logcat`.
final Logger appLogger = Logger(
  level: Level.info,
  printer: PrettyPrinter(
    methodCount: 0,
    colors: false,
    printEmojis: false,
    dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
  ),
);
