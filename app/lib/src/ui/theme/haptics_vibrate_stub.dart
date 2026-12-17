/// Native builds have no `navigator.vibrate`. Haptics there go through the platform channel.
bool vibrateWeb(int ms) => false;
