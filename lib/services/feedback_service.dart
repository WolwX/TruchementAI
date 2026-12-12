import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import '../config/ai_config.dart';

/// Génère et joue des bips audio pour signaler les changements d'état.
/// Les sons sont générés en mémoire (onde sinusoïdale → WAV PCM 16 bits mono)
/// afin d'éviter tout asset bundlé et de garantir la lecture via le canal
/// média Bluetooth (contrairement aux sons système Android).
class FeedbackService {
  final AudioPlayer _player = AudioPlayer();

  /// Génère un WAV PCM 16 bits mono en mémoire.
  Uint8List _generateWav(double frequency, int durationMs,
      {double volume = 0.4}) {
    const int sampleRate = 44100;
    final int numSamples = (sampleRate * durationMs / 1000).round();
    final int dataSize = numSamples * 2; // 16 bits = 2 octets / sample
    final ByteData buf = ByteData(44 + dataSize);

    // ── RIFF header ──────────────────────────────────────────────────────────
    _writeAscii(buf, 0, 'RIFF');
    buf.setUint32(4, 36 + dataSize, Endian.little);
    _writeAscii(buf, 8, 'WAVE');

    // ── fmt sub-chunk ─────────────────────────────────────────────────────────
    _writeAscii(buf, 12, 'fmt ');
    buf.setUint32(16, 16, Endian.little);       // Subchunk1Size
    buf.setUint16(20, 1, Endian.little);        // AudioFormat = PCM
    buf.setUint16(22, 1, Endian.little);        // NumChannels = mono
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(28, sampleRate * 2, Endian.little); // ByteRate
    buf.setUint16(32, 2, Endian.little);        // BlockAlign
    buf.setUint16(34, 16, Endian.little);       // BitsPerSample

    // ── data sub-chunk ────────────────────────────────────────────────────────
    _writeAscii(buf, 36, 'data');
    buf.setUint32(40, dataSize, Endian.little);

    // ── Génération des samples (sinus avec enveloppe fade-in/out) ─────────────
    final int fadeSamples = (numSamples * 0.1).round().clamp(1, numSamples);
    for (int i = 0; i < numSamples; i++) {
      final double t = i / sampleRate;
      final double envelope = i < fadeSamples
          ? i / fadeSamples
          : i > numSamples - fadeSamples
              ? (numSamples - i) / fadeSamples
              : 1.0;
      final int sample =
          (32767 * volume * envelope * sin(2 * pi * frequency * t))
              .round()
              .clamp(-32768, 32767);
      buf.setInt16(44 + i * 2, sample, Endian.little);
    }

    return buf.buffer.asUint8List();
  }

  void _writeAscii(ByteData buf, int offset, String s) {
    for (int i = 0; i < s.length; i++) {
      buf.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  Future<void> _play(double frequency, int durationMs) async {
    final bytes = _generateWav(frequency, durationMs);
    await _player.play(BytesSource(bytes));
    // Attendre que le son soit terminé avant de rendre la main
    await Future.delayed(Duration(milliseconds: durationMs + 60));
  }

  /// Bip « écoute » — joué avant de démarrer l'enregistrement.
  /// Awaited : l'utilisateur commence à parler après le bip.
  Future<void> beepListen() =>
      _play(AiConfig.beepListenFreq, AiConfig.beepListenMs);

  /// Bip « traitement » — joué juste avant l'appel API.
  /// Peut être fire-and-forget car l'appel réseau est lancé derrière.
  Future<void> beepThink() =>
      _play(AiConfig.beepThinkFreq, AiConfig.beepThinkMs);

  /// Bip « réponse » — joué juste avant que le TTS commence à parler.
  Future<void> beepSpeak() =>
      _play(AiConfig.beepSpeakFreq, AiConfig.beepSpeakMs);

  void dispose() {
    _player.dispose();
  }
}
