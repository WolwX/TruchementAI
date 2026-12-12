import 'dart:async';

import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../config/ai_config.dart';

/// Encapsule `speech_to_text` (v7+).
///
/// VAD manuel à deux niveaux :
///
///   • [_silenceTimer]  — déclenché [sttPauseFor] après le DERNIER partiel
///                        dont le CONTENU a changé (évite le reset par les
///                        partiels "heartbeat" identiques d'Android).
///                        Complète le completer DIRECTEMENT sans attendre
///                        onStatus (non fiable sur Android).
///
///   • [_noSpeechTimer] — déclenché [sttNoSpeechTimeout] si aucun mot n'a
///                        été capté du tout → retour à idle immédiat.
///
/// Sécurité absolue : `_stt.listen()` lui-même est soumis à un timeout de
/// [_sttStartTimeout] secondes pour ne jamais bloquer l'attente sur la
/// couche plateforme (Bluetooth, moteur STT lent, etc.).
class SpeechService {
  final SpeechToText _stt = SpeechToText();
  bool _initialized = false;

  Completer<String?>? _listenCompleter;
  String _lastWords = '';
  /// Dernier contenu qui a provoqué un reset du _silenceTimer.
  /// Si les partiels envoient le même texte en boucle (heartbeat Android),
  /// le timer n'est PAS réinitialisé.
  String _lastTimerWords = '';
  bool _gotFinalResult = false;
  bool _hasReceivedAnyPartial = false;

  Timer? _silenceTimer;
  Timer? _noSpeechTimer;

  /// Timeout pour que `_stt.listen()` lui-même retourne.
  static const _sttStartTimeout = Duration(seconds: 8);

  // ─────────────────────────────────────────────────────────────────────────
  // Initialisation
  // ─────────────────────────────────────────────────────────────────────────

  Future<bool> initialize() async {
    if (_initialized) return true;
    _initialized = await _stt.initialize(
      onError: (error) {
        // ignore: avoid_print
        print('[SpeechService] Erreur STT : $error');
        // Même garde que onStatus : ne compléter que si la session a déjà
        // capté des partiels.
        //
        // Sans ce garde, un onError tardif de la session PRÉCÉDENTE
        // (déclenché par _stt.cancel() fire-and-forget) peut compléter
        // immédiatement le completer de la NOUVELLE session → écoute qui
        // s'arrête quasi instantanément sans qu'aucun mot n'ait été capté.
        //
        // Si l'erreur survient avant toute parole, le _noSpeechTimer
        // gère la sortie après sttNoSpeechTimeout secondes.
        if (_hasReceivedAnyPartial) {
          _completeWith(_lastWords.isEmpty ? null : _lastWords);
        } else {
          _stt.cancel().catchError((_) {});
        }
      },
      onStatus: (String status) {
        // Fallback uniquement si la session a effectivement capté des mots.
        //
        // Sans ce garde, l'onStatus('notListening') de la session PRÉCÉDENTE
        // (annulée en fire-and-forget) peut arriver après le démarrage de la
        // nouvelle session et compléter immédiatement le nouveau completer.
        //
        // Si aucun partiel reçu (_hasReceivedAnyPartial == false), on ignore
        // l'onStatus : c'est _noSpeechTimer qui gère la sortie après 10 s.
        if (status == 'done' || status == 'notListening') {
          if (!_gotFinalResult && _hasReceivedAnyPartial) {
            _completeWith(_lastWords.isEmpty ? null : _lastWords);
          }
        }
      },
      debugLogging: false,
    );
    return _initialized;
  }

  bool get isListening => _stt.isListening;
  bool get isAvailable => _initialized;

  // ─────────────────────────────────────────────────────────────────────────
  // Complétion centralisée
  // ─────────────────────────────────────────────────────────────────────────

  void _completeWith(String? value) {
    _silenceTimer?.cancel();
    _silenceTimer = null;
    _noSpeechTimer?.cancel();
    _noSpeechTimer = null;
    if (_listenCompleter != null && !_listenCompleter!.isCompleted) {
      _listenCompleter!.complete(value);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Écoute principale
  // ─────────────────────────────────────────────────────────────────────────

  /// Lance l'écoute et attend le résultat final.
  /// Retourne le texte reconnu, ou [null] si rien capté / annulé.
  Future<String?> listen({void Function(String partial)? onPartialResult}) async {
    if (!_initialized && !await initialize()) return null;
    if (!await _stt.hasPermission) return null;
    if (_stt.isListening) await _stt.stop();

    _lastWords = '';
    _lastTimerWords = '';
    _gotFinalResult = false;
    _hasReceivedAnyPartial = false;
    _silenceTimer?.cancel();
    _noSpeechTimer?.cancel();
    _listenCompleter = Completer<String?>();

    // ── Timer 1 : annulation si aucun mot capté ───────────────────────────
    _noSpeechTimer = Timer(AiConfig.sttNoSpeechTimeout, () {
      if (!_hasReceivedAnyPartial) {
        _completeWith(null);
        _stt.cancel().catchError((_) {});
      }
    });

    // ── Démarrage STT avec timeout plateforme ────────────────────────────
    // Sur certains appareils (Bluetooth, moteur lent), _stt.listen() peut
    // ne jamais retourner. On le limite à _sttStartTimeout secondes.
    late final bool started;
    try {
      started = await _stt
          .listen(
            onResult: (SpeechRecognitionResult result) {
              final words = result.recognizedWords;

              if (words.isNotEmpty) {
                // Premier mot → annule le timer "no speech"
                if (!_hasReceivedAnyPartial) {
                  _hasReceivedAnyPartial = true;
                  _noSpeechTimer?.cancel();
                  _noSpeechTimer = null;
                }

                _lastWords = words;
                onPartialResult?.call(_lastWords);

                // ── Timer 2 : VAD manuel ─────────────────────────────────
                // Reset UNIQUEMENT si le contenu a changé.
                // Évite que les partiels heartbeat identiques (même texte
                // renvoyé en boucle par Android) remettent le timer à zéro.
                if (!result.finalResult && _lastWords != _lastTimerWords) {
                  _lastTimerWords = _lastWords;
                  _silenceTimer?.cancel();
                  _silenceTimer = Timer(AiConfig.sttPauseFor, () {
                    _silenceTimer = null;
                    _completeWith(_lastWords.isEmpty ? null : _lastWords);
                    _stt.stop().catchError((_) {});
                  });
                }
              }

              // Résultat final natif → prioritaire sur le timer
              if (result.finalResult && !_gotFinalResult) {
                _gotFinalResult = true;
                _completeWith(_lastWords.isEmpty ? null : _lastWords);
              }
            },
            listenOptions: SpeechListenOptions(
              localeId: AiConfig.sttLocale,
              listenFor: AiConfig.sttListenFor,
              pauseFor: AiConfig.sttPauseFor,
              cancelOnError: true,
            ),
          )
          .timeout(_sttStartTimeout, onTimeout: () => false);
    } catch (_) {
      started = false;
    }

    if (!started) {
      _completeWith(null);
      _listenCompleter = null;
      return null;
    }

    // Garde-fou absolu
    final result = await _listenCompleter!.future.timeout(
      AiConfig.sttListenFor + const Duration(seconds: 5),
      onTimeout: () => _lastWords.isEmpty ? null : _lastWords,
    );
    _listenCompleter = null;
    return result;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Contrôle manuel
  // ─────────────────────────────────────────────────────────────────────────

  /// Arrête l'écoute et retourne le texte accumulé.
  void stop() {
    _completeWith(_lastWords.isEmpty ? null : _lastWords);
    _stt.stop().catchError((_) {});
  }

  /// Annule l'écoute et force un résultat null — synchrone, retour immédiat.
  void cancelAndDiscard() {
    _lastWords = '';
    _gotFinalResult = true;
    _completeWith(null);
    _stt.cancel().catchError((_) {});
  }
}
