import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/ai_config.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Lecteur audio PCM en file (évite les chevauchements)
// ─────────────────────────────────────────────────────────────────────────────

class _PcmAudioQueue {
  final AudioPlayer _player = AudioPlayer();
  final List<Uint8List> _queue = [];
  bool _busy = false;

  void enqueue(Uint8List wav) {
    _queue.add(wav);
    if (!_busy) unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_busy) return;
    _busy = true;
    while (_queue.isNotEmpty) {
      final wav = _queue.removeAt(0);
      final done = Completer<void>();
      final sub = _player.onPlayerComplete.listen((_) {
        if (!done.isCompleted) done.complete();
      });
      await _player.play(BytesSource(wav));
      await done.future.timeout(const Duration(seconds: 60), onTimeout: () {});
      await sub.cancel();
    }
    _busy = false;
    if (_queue.isNotEmpty) unawaited(_drain());
  }

  Future<void> stop() async {
    _queue.clear();
    _busy = false;
    await _player.stop();
  }

  void dispose() => _player.dispose();
}

// ─────────────────────────────────────────────────────────────────────────────
// Service Realtime OpenAI
// ─────────────────────────────────────────────────────────────────────────────

/// Encapsule la connexion WebSocket à l'API Realtime OpenAI (`gpt-4o-realtime-preview`).
///
/// Flux audio :
///   - Entrée  : micro → PCM16 24 kHz mono → base64 → WebSocket
///   - Sortie  : WebSocket → base64 PCM16 → WAV → [_PcmAudioQueue] → HP
///
/// Le VAD est géré côté serveur (server_vad). L'app n'a qu'à maintenir le
/// stream micro ouvert et réagir aux événements.
class RealtimeService {
  // ── Callbacks (à renseigner avant connect()) ─────────────────────────────
  void Function()? onConnected;
  void Function(String partial)? onUserTranscriptDelta;
  void Function(String full)? onUserTranscriptDone;
  void Function(String delta)? onResponseTextDelta;
  void Function()? onSpeechStarted;
  void Function()? onSpeechEnded;
  void Function()? onResponseDone;
  void Function(String message)? onError;

  // ── Internes ──────────────────────────────────────────────────────────────
  WebSocketChannel? _ws;
  StreamSubscription? _wsSub;
  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Uint8List>? _micSub;
  final _PcmAudioQueue _audioQueue = _PcmAudioQueue();

  // Buffer des chunks PCM reçus pour la réponse en cours
  final List<Uint8List> _pcmBuffer = [];

  bool _connected = false;
  bool get isConnected => _connected;

  // ─────────────────────────────────────────────────────────────────────────
  // Connexion
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> connect({
    required String apiKey,
    required String voice,
  }) async {
    _ws = IOWebSocketChannel.connect(
      Uri.parse(AiConfig.realtimeWsUrl),
      headers: {
        'Authorization': 'Bearer $apiKey',
        'OpenAI-Beta': 'realtime=v1',
      },
    );

    _wsSub = _ws!.stream.listen(
      (message) => _handleEvent(
        jsonDecode(message as String) as Map<String, dynamic>,
        voice: voice,
      ),
      onError: (e) {
        _connected = false;
        onError?.call('WebSocket erreur : $e');
      },
      onDone: () {
        _connected = false;
      },
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Envoi des événements WebSocket
  // ─────────────────────────────────────────────────────────────────────────

  void _send(Map<String, dynamic> event) {
    _ws?.sink.add(jsonEncode(event));
  }

  void _sendSessionUpdate(String voice) {
    _send({
      'type': 'session.update',
      'session': {
        'modalities': ['text', 'audio'],
        'voice': voice,
        'input_audio_format': AiConfig.realtimeAudioFormat,
        'output_audio_format': AiConfig.realtimeAudioFormat,
        'input_audio_transcription': {'model': AiConfig.openAiSttModel},
        'turn_detection': {
          'type': 'server_vad',
          'threshold': 0.5,
          'prefix_padding_ms': 300,
          'silence_duration_ms': 700,
        },
        'instructions': AiConfig.systemPrompt,
        'temperature': AiConfig.chatTemperature,
        'max_response_output_tokens': AiConfig.chatMaxTokens,
      },
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Micro
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> startMicrophone() async {
    if (!await _recorder.hasPermission()) {
      onError?.call('Permission micro refusée');
      return;
    }

    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: AiConfig.realtimeSampleRate,
        numChannels: 1,
      ),
    );

    _micSub = stream.listen((chunk) {
      if (_connected) {
        _send({
          'type': 'input_audio_buffer.append',
          'audio': base64Encode(chunk),
        });
      }
    });
  }

  Future<void> stopMicrophone() async {
    await _micSub?.cancel();
    _micSub = null;
    await _recorder.stop();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Réception des événements
  // ─────────────────────────────────────────────────────────────────────────

  void _handleEvent(Map<String, dynamic> event, {required String voice}) {
    final type = event['type'] as String? ?? '';

    switch (type) {
      // Session prête → configurer et démarrer le micro
      case 'session.created':
        _connected = true;
        _sendSessionUpdate(voice);
        unawaited(startMicrophone());
        onConnected?.call();

      // Transcription partielle de l'utilisateur
      case 'conversation.item.input_audio_transcription.delta':
        onUserTranscriptDelta?.call(event['delta'] as String? ?? '');

      // Transcription finale de l'utilisateur
      case 'conversation.item.input_audio_transcription.completed':
        onUserTranscriptDone?.call(event['transcript'] as String? ?? '');

      // Début de parole détecté par le VAD serveur
      case 'input_audio_buffer.speech_started':
        // Interrompre l'audio en cours si l'utilisateur coupe la parole
        unawaited(_audioQueue.stop());
        _pcmBuffer.clear();
        onSpeechStarted?.call();

      // Fin de parole détectée
      case 'input_audio_buffer.speech_stopped':
        onSpeechEnded?.call();

      // Chunk audio de la réponse IA (PCM16 base64)
      case 'response.audio.delta':
        final b64 = event['delta'] as String? ?? '';
        if (b64.isNotEmpty) {
          _pcmBuffer.add(base64Decode(b64));
          _maybeFlushAudio();
        }

      // Fin du flux audio → vider le buffer restant
      case 'response.audio.done':
        _flushAudio();

      // Token texte de la réponse (pour affichage chat)
      case 'response.audio_transcript.delta':
        onResponseTextDelta?.call(event['delta'] as String? ?? '');

      // Réponse complète (texte + audio)
      case 'response.done':
        onResponseDone?.call();

      case 'error':
        final err = event['error'] as Map<String, dynamic>?;
        onError?.call(err?['message'] as String? ?? 'Erreur API Realtime');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Gestion du buffer audio de sortie
  // ─────────────────────────────────────────────────────────────────────────

  // Joue dès que le buffer dépasse ~400 ms d'audio (réduit la latence)
  static final int _flushThreshold =
      (AiConfig.realtimeSampleRate *
              2 * // 16 bits = 2 octets par sample
              AiConfig.realtimePlaybackBufferMs ~/
              1000);

  void _maybeFlushAudio() {
    final total = _pcmBuffer.fold<int>(0, (s, c) => s + c.length);
    if (total >= _flushThreshold) _flushAudio();
  }

  void _flushAudio() {
    if (_pcmBuffer.isEmpty) return;

    // Concaténer les chunks PCM
    final totalBytes = _pcmBuffer.fold<int>(0, (s, c) => s + c.length);
    final pcm = Uint8List(totalBytes);
    var offset = 0;
    for (final chunk in _pcmBuffer) {
      pcm.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    _pcmBuffer.clear();

    _audioQueue.enqueue(_pcmToWav(pcm));
  }

  /// Convertit du PCM16 brut en WAV (24 kHz, 16 bits, mono).
  static Uint8List _pcmToWav(Uint8List pcm) {
    const sampleRate = AiConfig.realtimeSampleRate;
    const channels = 1;
    const bitsPerSample = 16;
    final dataSize = pcm.length;
    final buf = ByteData(44 + dataSize);

    void ascii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        buf.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    buf.setUint32(4, 36 + dataSize, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    buf.setUint32(16, 16, Endian.little);
    buf.setUint16(20, 1, Endian.little); // PCM
    buf.setUint16(22, channels, Endian.little);
    buf.setUint32(24, sampleRate, Endian.little);
    buf.setUint32(
        28, sampleRate * channels * bitsPerSample ~/ 8, Endian.little);
    buf.setUint16(32, channels * bitsPerSample ~/ 8, Endian.little);
    buf.setUint16(34, bitsPerSample, Endian.little);
    ascii(36, 'data');
    buf.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < pcm.length; i++) {
      buf.setUint8(44 + i, pcm[i]);
    }

    return buf.buffer.asUint8List();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Déconnexion
  // ─────────────────────────────────────────────────────────────────────────

  Future<void> disconnect() async {
    _connected = false;
    await stopMicrophone();
    await _audioQueue.stop();
    _pcmBuffer.clear();
    await _wsSub?.cancel();
    await _ws?.sink.close();
    _ws = null;
  }

  void dispose() {
    unawaited(disconnect());
    _audioQueue.dispose();
    _recorder.dispose();
  }
}
