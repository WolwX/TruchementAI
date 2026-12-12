import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

import '../config/ai_config.dart';

/// Encapsule `flutter_tts`.
/// L'interface est volontairement simple pour permettre de brancher plus tard
/// la TTS OpenAI (voix plus naturelle) derrière la même façade.
class TtsService {
  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;

  // Completer en cours — permet à stop() de débloquer speak() immédiatement.
  Completer<void>? _pendingCompleter;

  Future<void> initialize() async {
    if (_initialized) return;
    await _tts.setLanguage(AiConfig.ttsLanguage);
    await _tts.setSpeechRate(AiConfig.ttsSpeechRate);
    await _tts.setVolume(AiConfig.ttsVolume);
    await _tts.setPitch(AiConfig.ttsPitch);
    _initialized = true;
  }

  /// Met à jour la vitesse de parole à la volée (ex. après un changement de settings).
  Future<void> setSpeechRate(double rate) async {
    await _tts.setSpeechRate(rate);
  }

  /// Lit [text] vocalement et attend la fin de la lecture.
  /// Peut être interrompu par [stop()].
  Future<void> speak(String text) async {
    if (!_initialized) await initialize();

    // Arrêter toute lecture précédente
    await stop();

    final completer = Completer<void>();
    _pendingCompleter = completer;

    _tts.setCompletionHandler(() {
      if (!completer.isCompleted) completer.complete();
    });
    _tts.setErrorHandler((message) {
      if (!completer.isCompleted) {
        completer.completeError(Exception('TTS error: $message'));
      }
    });

    await _tts.speak(text);

    // Garde-fou : 5 min max, ou déblocage via stop()
    await completer.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () {},
    );
    _pendingCompleter = null;
  }

  /// Arrête la lecture en cours et débloque tout [speak()] en attente.
  Future<void> stop() async {
    final c = _pendingCompleter;
    _pendingCompleter = null;
    if (c != null && !c.isCompleted) c.complete();
    await _tts.stop();
  }

  void dispose() {
    _pendingCompleter?.complete();
    _tts.stop();
  }
}
