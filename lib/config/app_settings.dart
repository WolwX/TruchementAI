import 'package:shared_preferences/shared_preferences.dart';

import 'ai_config.dart';

enum ConversationMode { standard, realtime }

/// Paramètres utilisateur persistés via shared_preferences.
class AppSettings {
  static const _keyMode    = 'conversation_mode';
  static const _keyVoice   = 'realtime_voice';
  static const _keyPrompt  = 'system_prompt';
  static const _keyTtsRate = 'tts_speech_rate';

  ConversationMode mode;
  String realtimeVoice;
  String systemPrompt;
  double ttsSpeechRate;

  AppSettings({
    this.mode          = ConversationMode.standard,
    this.realtimeVoice = AiConfig.realtimeDefaultVoice,
    this.systemPrompt  = AiConfig.systemPrompt,
    this.ttsSpeechRate = AiConfig.ttsSpeechRate,
  });

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final modeStr = prefs.getString(_keyMode) ?? 'standard';
    return AppSettings(
      mode: modeStr == 'realtime'
          ? ConversationMode.realtime
          : ConversationMode.standard,
      realtimeVoice: prefs.getString(_keyVoice)   ?? AiConfig.realtimeDefaultVoice,
      systemPrompt:  prefs.getString(_keyPrompt)  ?? AiConfig.systemPrompt,
      ttsSpeechRate: prefs.getDouble(_keyTtsRate) ?? AiConfig.ttsSpeechRate,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setString(_keyMode,
          mode == ConversationMode.realtime ? 'realtime' : 'standard'),
      prefs.setString(_keyVoice,   realtimeVoice),
      prefs.setString(_keyPrompt,  systemPrompt),
      prefs.setDouble(_keyTtsRate, ttsSpeechRate),
    ]);
  }

  AppSettings copyWith({
    ConversationMode? mode,
    String? realtimeVoice,
    String? systemPrompt,
    double? ttsSpeechRate,
  }) =>
      AppSettings(
        mode:          mode          ?? this.mode,
        realtimeVoice: realtimeVoice ?? this.realtimeVoice,
        systemPrompt:  systemPrompt  ?? this.systemPrompt,
        ttsSpeechRate: ttsSpeechRate ?? this.ttsSpeechRate,
      );
}
