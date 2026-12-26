/// Whether to eagerly force the semantics tree on at startup.
/// Native platforms activate semantics automatically when a screen reader is running.
bool get shouldForceSemantics => const bool.fromEnvironment('YAP_FORCE_SEMANTICS');
