import 'package:material_ui/material_ui.dart';

String voiceTime(Duration duration) {
  final seconds = duration.inSeconds;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class VoiceWaveform extends StatelessWidget {
  const VoiceWaveform({
    super.key,
    required this.levels,
    required this.color,
    required this.playedColor,
    this.progress = 0,
  });
  final List<double> levels;
  final Color color;
  final Color playedColor;
  final double progress;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _WavePainter(levels, color, playedColor, progress),
    size: const Size(double.infinity, 32),
  );
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.levels, this.color, this.playedColor, this.progress);
  final List<double> levels;
  final Color color;
  final Color playedColor;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (levels.isEmpty) return;
    final count = (size.width / 4).floor().clamp(1, levels.length);
    final step = size.width / count;
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2;
    for (var i = 0; i < count; i++) {
      final index = (i * levels.length / count).floor();
      final height = 3 + (size.height - 3) * levels[index].clamp(0.0, 1.0);
      final x = (i + 0.5) * step;
      paint.color = x / size.width <= progress ? playedColor : color;
      canvas.drawLine(
        Offset(x, (size.height - height) / 2),
        Offset(x, (size.height + height) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.levels != levels ||
      old.color != color ||
      old.playedColor != playedColor ||
      old.progress != progress;
}
