// The limits of a voice message (docs/V3_PLAN.md 10.2). Pure constants, shared by the state, the
// recorders and the models.

/// The shortest recording that is sent. Shorter ones are discarded.
const minVoiceMs = 1000;

/// The longest recording. The recorder stops here by itself.
const maxVoiceMs = 5 * 60 * 1000;

/// The largest encoded recording that is sent.
const maxVoiceBytes = 8 * 1024 * 1024;

/// Waveform peaks per voice message, each 0..255.
const voicePeakCount = 64;
