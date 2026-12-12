/// Centralise tous les identifiants de modèles et constantes d'API.
/// ⚠️  Vérifier les noms de modèles sur https://platform.openai.com/docs/models
class AiConfig {
  // ── OpenAI REST (mode standard) ───────────────────────────────────────────
  static const String openAiBaseUrl = 'https://api.openai.com/v1';
  static const String openAiChatModel = 'gpt-4o';
  static const String openAiSttModel = 'whisper-1';

  static const int chatMaxTokens = 400;
  static const double chatTemperature = 0.7;
  static const int historyMaxMessages = 10;

  static const String systemPrompt =
      'Tu es Truchement, un assistant vocal discret et utile. '
      'Tes réponses sont lues à voix haute, donc sois concis et direct. '
      'Évite toute mise en forme markdown (pas de listes à puces, pas d\'astérisques, '
      'pas de titres, pas de gras). Réponds en français sauf si l\'utilisateur '
      'utilise une autre langue.';

  // ── OpenAI Realtime (mode temps réel) ────────────────────────────────────
  static const String realtimeWsUrl =
      'wss://api.openai.com/v1/realtime?model=gpt-4o-realtime-preview';

  /// Voix disponibles pour l'API Realtime.
  /// Vérifier https://platform.openai.com/docs/guides/realtime
  static const List<String> realtimeVoices = [
    'alloy', 'echo', 'fable', 'onyx', 'nova', 'shimmer',
  ];
  static const String realtimeDefaultVoice = 'nova';

  /// Format audio d'entrée/sortie attendu par l'API Realtime.
  static const String realtimeAudioFormat = 'pcm16';
  static const int realtimeSampleRate = 24000; // Hz

  /// Taille du buffer audio avant envoi au lecteur (ms de son).
  static const int realtimePlaybackBufferMs = 400;

  // ── Reconnaissance vocale (mode standard, speech_to_text) ─────────────────
  static const String sttLocale = 'fr_FR';
  static const Duration sttListenFor = Duration(seconds: 30);
  static const Duration sttPauseFor = Duration(seconds: 3);
  // Annulation automatique si aucun mot capté dans ce délai après appui.
  static const Duration sttNoSpeechTimeout = Duration(seconds: 10);

  // ── TTS locale (mode standard, flutter_tts) ───────────────────────────────
  static const String ttsLanguage = 'fr-FR';
  static const double ttsSpeechRate = 0.5;
  static const double ttsVolume = 1.0;
  static const double ttsPitch = 1.0;

  // ── Bips de feedback ─────────────────────────────────────────────────────
  static const double beepListenFreq = 880.0;
  static const int beepListenMs = 180;
  static const double beepThinkFreq = 660.0;
  static const int beepThinkMs = 120;
  static const double beepSpeakFreq = 440.0;
  static const int beepSpeakMs = 180;
}
