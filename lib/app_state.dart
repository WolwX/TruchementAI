import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'config/ai_config.dart';
import 'config/app_settings.dart';
import 'services/ai_service.dart';
import 'services/feedback_service.dart';
import 'services/realtime_service.dart';
import 'services/speech_service.dart';
import 'services/tts_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// États de la machine à états
// ─────────────────────────────────────────────────────────────────────────────

enum AppStatus { idle, listening, thinking, speaking }

// ─────────────────────────────────────────────────────────────────────────────
// Modèle d'un message dans la fenêtre de chat
// ─────────────────────────────────────────────────────────────────────────────

class ChatMessage {
  final String role; // 'user' | 'assistant'
  String content;
  bool isStreaming;
  final DateTime timestamp;

  ChatMessage({
    required this.role,
    this.content = '',
    this.isStreaming = false,
  }) : timestamp = DateTime.now();

  bool get isUser => role == 'user';
}

// ─────────────────────────────────────────────────────────────────────────────
// Contrôleur principal
// ─────────────────────────────────────────────────────────────────────────────

class AppController extends ChangeNotifier {
  // ── État observable ────────────────────────────────────────────────────────
  AppStatus status = AppStatus.idle;
  String? errorMessage;
  bool isReady = false;
  bool realtimeSessionActive = false;
  AppSettings settings = AppSettings();
  final List<ChatMessage> messages = [];

  // ── Services ───────────────────────────────────────────────────────────────
  final SpeechService _speech = SpeechService();
  final TtsService _tts = TtsService();
  final FeedbackService _feedback = FeedbackService();
  final RealtimeService _realtime = RealtimeService();
  late final AiService _ai;

  // ── Historique OpenAI ─────────────────────────────────────────────────────
  final List<Map<String, String>> _history = [];

  // ── File TTS (mode standard) ──────────────────────────────────────────────
  final List<String> _ttsPending = [];
  bool _ttsBusy = false;
  static final _sentenceEndRe = RegExp(r'[.!?…]+(?:\s|$)');

  // ── Annulation du pipeline en cours ───────────────────────────────────────
  bool _pipelineCancelled = false;
  int _pipelineId = 0; // Incrémenté à chaque annulation pour invalider le finally

  // ── Annulation de l'écoute STT ────────────────────────────────────────────
  // Mis à true par cancelCurrentAction() pour que startConversation() sorte
  // immédiatement sans attendre la fin du cancel plateforme.
  bool _listenCancelled = false;

  // ── Realtime : messages en cours ──────────────────────────────────────────
  ChatMessage? _rtUserMsg;
  ChatMessage? _rtAssistantMsg;

  // ─────────────────────────────────────────────────────────────────────────
  // Initialisation
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> initialize() async {
    try {
      settings = await AppSettings.load();
      final apiKey = dotenv.env['OPENAI_API_KEY'] ?? '';

      // ── Validation immédiate de la clé API ────────────────────────────────
      if (apiKey.isEmpty) {
        errorMessage =
            'Clé API manquante — ajoutez OPENAI_API_KEY=sk-… dans le fichier .env.';
      }

      _ai = OpenAiService(apiKey: apiKey);
      await _tts.initialize();
      await _tts.setSpeechRate(settings.ttsSpeechRate);

      final sttReady = await _speech.initialize();
      if (!sttReady) {
        errorMessage = 'Reconnaissance vocale indisponible sur cet appareil.';
      }
      isReady = true;
    } catch (e) {
      errorMessage = 'Erreur init : $e';
      isReady = true;
    }
    notifyListeners();
  }

  Future<void> reloadSettings() async {
    final wasRealtime = settings.mode == ConversationMode.realtime;
    settings = await AppSettings.load();
    await _tts.setSpeechRate(settings.ttsSpeechRate);
    if (wasRealtime &&
        settings.mode != ConversationMode.realtime &&
        realtimeSessionActive) {
      await _stopRealtimeSession();
    }
    notifyListeners();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Mode standard — bouton Parler (voix)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> startConversation() async {
    if (status != AppStatus.idle) return;
    await _tts.stop();
    _ttsPending.clear();

    _listenCancelled = false;
    status = AppStatus.listening;
    errorMessage = null;

    final userMsg = ChatMessage(role: 'user', isStreaming: true);
    messages.add(userMsg);
    notifyListeners();

    try {
      await _feedback.beepListen();

      // Sortie immédiate si l'utilisateur a annulé pendant le bip
      if (_listenCancelled) return;

      final String? spokenText = await _speech.listen(
        onPartialResult: (partial) {
          userMsg.content = partial;
          notifyListeners();
        },
      );

      // Sortie immédiate si l'utilisateur a annulé pendant l'écoute
      if (_listenCancelled) return;

      if (spokenText == null || spokenText.trim().isEmpty) {
        messages.removeLast();
        status = AppStatus.idle;
        notifyListeners();
        return;
      }

      userMsg.content = spokenText.trim();
      userMsg.isStreaming = false;
      notifyListeners();

      await _runStandardPipeline(spokenText.trim());
    } catch (e) {
      errorMessage = 'Erreur écoute : ${e.toString().replaceFirst("Exception: ", "")}';
    } finally {
      // Filet de sécurité absolu : si une exception a été levée après le
      // passage en listening (ex. plateforme STT bloquée), on remet à idle.
      if (status == AppStatus.listening) {
        if (messages.isNotEmpty &&
            messages.last.isUser &&
            messages.last.isStreaming) {
          messages.removeLast();
        }
        status = AppStatus.idle;
        notifyListeners();
      }
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Mode standard — saisie texte manuelle
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> sendTextMessage(String text) async {
    if (text.trim().isEmpty || status != AppStatus.idle) return;
    await _tts.stop();
    _ttsPending.clear();
    errorMessage = null;

    final userMsg = ChatMessage(role: 'user', content: text.trim());
    messages.add(userMsg);
    notifyListeners();

    await _runStandardPipeline(text.trim());
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Annulation universelle — bouton d'échappement pour tous les états
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> cancelCurrentAction() async {
    switch (status) {
      case AppStatus.idle:
        return;

      case AppStatus.listening:
        // 1. Marque le flag → startConversation() ignorera le résultat STT
        _listenCancelled = true;
        // 2. Annule le STT sans await (synchrone, fire-and-forget)
        _speech.cancelAndDiscard();
        // 3. Nettoie le message utilisateur en cours (vide ou partiel)
        if (messages.isNotEmpty && messages.last.isUser && messages.last.isStreaming) {
          messages.removeLast();
        }
        // 4. Retour immédiat à idle — pas besoin d'attendre la plateforme
        status = AppStatus.idle;
        notifyListeners();
        break;

      case AppStatus.thinking:
        // Invalide le pipeline en cours et force le retour à idle immédiatement.
        _pipelineCancelled = true;
        _pipelineId++;
        // Nettoie le message assistant vide ou partiel
        if (messages.isNotEmpty && !messages.last.isUser) {
          if (messages.last.content.isEmpty) {
            messages.removeLast();
          } else {
            messages.last.isStreaming = false;
          }
        }
        _ttsPending.clear();
        status = AppStatus.idle;
        notifyListeners();
        break;

      case AppStatus.speaking:
        await stopSpeaking();
        break;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Interruption de la parole en cours (mode standard)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> stopSpeaking() async {
    if (status != AppStatus.speaking) return;
    _ttsPending.clear();
    await _tts.stop();
    status = AppStatus.idle;
    notifyListeners();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Pipeline partagé (voix + texte → IA → streaming → TTS)
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> _runStandardPipeline(String userText) async {
    _pipelineCancelled = false;
    final myPipelineId = ++_pipelineId;

    status = AppStatus.thinking;
    unawaited(_feedback.beepThink());
    notifyListeners();

    final assistantMsg = ChatMessage(role: 'assistant', isStreaming: true);
    messages.add(assistantMsg);
    notifyListeners();

    final historySnapshot = List<Map<String, String>>.unmodifiable(_history);
    final sentenceBuffer = StringBuffer();
    bool firstChunk = true;

    try {
      await for (final chunk in _ai.chatStream(
        userText,
        history: historySnapshot,
        systemPrompt: settings.systemPrompt,
      )) {
        // Pipeline annulé entre deux chunks → on sort
        if (_pipelineCancelled) break;

        if (firstChunk) {
          firstChunk = false;
          status = AppStatus.speaking;
          await _feedback.beepSpeak();
        }
        assistantMsg.content += chunk;
        sentenceBuffer.write(chunk);
        notifyListeners();
        _flushSentences(sentenceBuffer, force: false);
      }

      // Ne pas continuer si annulé
      if (_pipelineCancelled) return;

      _flushSentences(sentenceBuffer, force: true);
      assistantMsg.isStreaming = false;
      notifyListeners();

      _history.addAll([
        {'role': 'user', 'content': userText},
        {'role': 'assistant', 'content': assistantMsg.content},
      ]);
      if (_history.length > AiConfig.historyMaxMessages) {
        _history.removeRange(0, _history.length - AiConfig.historyMaxMessages);
      }

      while (_ttsBusy || _ttsPending.isNotEmpty) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    } catch (e) {
      if (_pipelineCancelled) return;
      assistantMsg.isStreaming = false;
      if (assistantMsg.content.isEmpty) {
        assistantMsg.content =
            '⚠ ${e.toString().replaceFirst("Exception: ", "")}';
      }
      errorMessage = e.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    } finally {
      assistantMsg.isStreaming = false;
      // Ne pas écraser l'état si ce pipeline a été invalidé par une annulation
      if (_pipelineId == myPipelineId) {
        status = AppStatus.idle;
        notifyListeners();
      }
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // File TTS phrase par phrase (mode standard)
  // ─────────────────────────────────────────────────────────────────────────

  void _flushSentences(StringBuffer buffer, {required bool force}) {
    String text = buffer.toString();
    while (true) {
      final match = _sentenceEndRe.firstMatch(text);
      if (match == null) break;
      final sentence = text.substring(0, match.end).trim();
      text = text.substring(match.end);
      if (sentence.isNotEmpty) _enqueueSentence(sentence);
    }
    buffer.clear();
    if (force && text.trim().isNotEmpty) {
      _enqueueSentence(text.trim());
    } else {
      buffer.write(text);
    }
  }

  void _enqueueSentence(String s) {
    _ttsPending.add(s);
    unawaited(_drainTts());
  }

  Future<void> _drainTts() async {
    if (_ttsBusy) return;
    _ttsBusy = true;
    while (_ttsPending.isNotEmpty) {
      final s = _ttsPending.removeAt(0);
      try {
        await _tts.speak(s);
      } catch (_) {}
    }
    _ttsBusy = false;
    if (_ttsPending.isNotEmpty) unawaited(_drainTts());
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Mode Realtime — toggle session WebSocket
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> toggleRealtimeSession() async {
    if (realtimeSessionActive) {
      await _stopRealtimeSession();
    } else {
      await _startRealtimeSession();
    }
  }

  Future<void> _startRealtimeSession() async {
    final apiKey = dotenv.env['OPENAI_API_KEY'] ?? '';
    realtimeSessionActive = true;
    status = AppStatus.thinking; // connexion en cours
    errorMessage = null;
    notifyListeners();

    _realtime.onConnected = () {
      status = AppStatus.listening;
      notifyListeners();
    };

    _realtime.onSpeechStarted = () {
      if (_rtAssistantMsg != null && _rtAssistantMsg!.isStreaming) {
        if (_rtAssistantMsg!.content.isEmpty) messages.removeLast();
        _rtAssistantMsg!.isStreaming = false;
        _rtAssistantMsg = null;
      }
      status = AppStatus.listening;
      _rtUserMsg = ChatMessage(role: 'user', isStreaming: true);
      messages.add(_rtUserMsg!);
      notifyListeners();
    };

    _realtime.onUserTranscriptDelta = (partial) {
      _rtUserMsg?.content = partial;
      notifyListeners();
    };

    _realtime.onUserTranscriptDone = (full) {
      if (_rtUserMsg != null) {
        _rtUserMsg!.content = full.isEmpty ? '…' : full;
        _rtUserMsg!.isStreaming = false;
      }
      _rtAssistantMsg = ChatMessage(role: 'assistant', isStreaming: true);
      messages.add(_rtAssistantMsg!);
      status = AppStatus.thinking;
      notifyListeners();
    };

    _realtime.onSpeechEnded = () {
      status = AppStatus.thinking;
      notifyListeners();
    };

    _realtime.onResponseTextDelta = (delta) {
      if (status != AppStatus.speaking) status = AppStatus.speaking;
      _rtAssistantMsg?.content += delta;
      notifyListeners();
    };

    _realtime.onResponseDone = () {
      _rtAssistantMsg?.isStreaming = false;
      if (_rtUserMsg != null && _rtAssistantMsg != null) {
        _history.addAll([
          {'role': 'user', 'content': _rtUserMsg!.content},
          {'role': 'assistant', 'content': _rtAssistantMsg!.content},
        ]);
        if (_history.length > AiConfig.historyMaxMessages) {
          _history.removeRange(
              0, _history.length - AiConfig.historyMaxMessages);
        }
      }
      _rtUserMsg = null;
      _rtAssistantMsg = null;
      status = AppStatus.listening;
      notifyListeners();
    };

    _realtime.onError = (err) {
      _rtUserMsg?.isStreaming = false;
      _rtAssistantMsg?.isStreaming = false;
      _rtUserMsg = null;
      _rtAssistantMsg = null;
      errorMessage = err;
      realtimeSessionActive = false;
      status = AppStatus.idle;
      notifyListeners();
    };

    try {
      await _realtime.connect(
        apiKey: apiKey,
        voice: settings.realtimeVoice,
      );
    } catch (e) {
      errorMessage = 'Connexion Realtime impossible : $e';
      realtimeSessionActive = false;
      status = AppStatus.idle;
      notifyListeners();
    }
  }

  Future<void> _stopRealtimeSession() async {
    await _realtime.disconnect();
    _rtUserMsg?.isStreaming = false;
    _rtAssistantMsg?.isStreaming = false;
    _rtUserMsg = null;
    _rtAssistantMsg = null;
    realtimeSessionActive = false;
    status = AppStatus.idle;
    notifyListeners();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Utilitaires
  // ─────────────────────────────────────────────────────────────────────────

  void clearHistory() {
    _history.clear();
    messages.clear();
    errorMessage = null;
    notifyListeners();
  }

  String get statusLabel {
    if (realtimeSessionActive) {
      switch (status) {
        case AppStatus.idle:      return 'Session active';
        case AppStatus.listening: return 'Écoute…';
        case AppStatus.thinking:  return 'Traitement…';
        case AppStatus.speaking:  return 'Réponse…';
      }
    }
    switch (status) {
      case AppStatus.idle:      return 'En attente';
      case AppStatus.listening: return 'Écoute…';
      case AppStatus.thinking:  return 'Traitement…';
      case AppStatus.speaking:  return 'Réponse…';
    }
  }

  @override
  void dispose() {
    _tts.dispose();
    _feedback.dispose();
    _realtime.dispose();
    super.dispose();
  }
}
