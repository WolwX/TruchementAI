import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config/ai_config.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Interface abstraite
// ─────────────────────────────────────────────────────────────────────────────

/// Contrat que chaque fournisseur d'IA doit implémenter.
/// Pour ajouter Claude, Gemini, etc. : nouvelle classe qui implémente [AiService].
abstract class AiService {
  /// Appel standard (non-streaming) — garde-fou si le streaming n'est pas dispo.
  Future<String> chat(
    String userMessage, {
    List<Map<String, String>>? history,
    String? systemPrompt,
  });

  /// Appel streaming (Server-Sent Events) — yield chaque token au fil de l'eau.
  Stream<String> chatStream(
    String userMessage, {
    List<Map<String, String>>? history,
    String? systemPrompt,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// Implémentation OpenAI
// ─────────────────────────────────────────────────────────────────────────────

class OpenAiService implements AiService {
  final String _apiKey;
  final http.Client _client;

  OpenAiService({required String apiKey})
      : _apiKey = apiKey,
        _client = http.Client();

  List<Map<String, String>> _buildMessages(
    String userMessage, {
    List<Map<String, String>>? history,
    String? systemPrompt,
  }) =>
      [
        {'role': 'system', 'content': systemPrompt ?? AiConfig.systemPrompt},
        ...?history,
        {'role': 'user', 'content': userMessage},
      ];

  void _checkKey() {
    if (_apiKey.isEmpty) {
      throw Exception(
        'Clé API OpenAI manquante — vérifiez le fichier .env (OPENAI_API_KEY=sk-...).',
      );
    }
  }

  // ── Non-streaming ─────────────────────────────────────────────────────────

  @override
  Future<String> chat(
    String userMessage, {
    List<Map<String, String>>? history,
    String? systemPrompt,
  }) async {
    _checkKey();

    final response = await _client
        .post(
          Uri.parse('${AiConfig.openAiBaseUrl}/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_apiKey',
          },
          body: jsonEncode({
            'model': AiConfig.openAiChatModel,
            'messages': _buildMessages(userMessage,
                history: history, systemPrompt: systemPrompt),
            'max_tokens': AiConfig.chatMaxTokens,
            'temperature': AiConfig.chatTemperature,
          }),
        )
        .timeout(const Duration(seconds: 30));

    if (response.statusCode != 200) {
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      throw Exception(body['error']?['message'] ?? response.body);
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return (data['choices'] as List).first['message']['content'] as String;
  }

  // ── Streaming (SSE) ───────────────────────────────────────────────────────

  @override
  Stream<String> chatStream(
    String userMessage, {
    List<Map<String, String>>? history,
    String? systemPrompt,
  }) async* {
    _checkKey();

    final request = http.Request(
      'POST',
      Uri.parse('${AiConfig.openAiBaseUrl}/chat/completions'),
    );
    request.headers.addAll({
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $_apiKey',
    });
    request.body = jsonEncode({
      'model': AiConfig.openAiChatModel,
      'messages': _buildMessages(userMessage,
          history: history, systemPrompt: systemPrompt),
      'max_tokens': AiConfig.chatMaxTokens,
      'temperature': AiConfig.chatTemperature,
      'stream': true,
    });

    final streamedResponse = await _client.send(request);

    if (streamedResponse.statusCode != 200) {
      final body = await streamedResponse.stream.bytesToString();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      throw Exception(decoded['error']?['message'] ?? body);
    }

    await for (final line in streamedResponse.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (!line.startsWith('data: ')) continue;
      final data = line.substring(6).trim();
      if (data == '[DONE]') return;
      try {
        final json = jsonDecode(data) as Map<String, dynamic>;
        final choices = json['choices'] as List?;
        if (choices == null || choices.isEmpty) continue;
        final delta = choices.first['delta'] as Map<String, dynamic>?;
        final content = delta?['content'] as String?;
        if (content != null && content.isNotEmpty) yield content;
      } catch (_) {
        // Ignore les chunks SSE malformés
      }
    }
  }

  void dispose() {
    _client.close();
  }
}
