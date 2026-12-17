import 'dart:io';

/// Native-only: read the spike's auto-join settings from the process environment.
String? envValue(String name) => Platform.environment[name];
