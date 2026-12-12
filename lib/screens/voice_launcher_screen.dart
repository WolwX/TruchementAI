import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// This screen never initializes the API chat, microphone, STT or TTS services.
class VoiceLauncherScreen extends StatefulWidget {
  const VoiceLauncherScreen({super.key});

  @override
  State<VoiceLauncherScreen> createState() => _VoiceLauncherScreenState();
}

class _VoiceLauncherScreenState extends State<VoiceLauncherScreen> {
  static const _channel = MethodChannel(
    'fr.geekvanlife.truchement/media_button',
  );
  bool _loading = true;
  bool _busy = false;
  bool _armed = false;
  bool _waiting = false;
  bool _available = false;
  String _target = 'chatgpt';
  String _geminiMode = 'live';
  bool _deviceLocked = false;
  bool? _lastTapDeviceLocked;
  bool _liveAccessibility = false;
  bool _hangUpAccess = false;
  bool _launchRequested = false;
  bool _launchNeedsUnlock = false;
  bool _companionSupported = false;
  bool _companionAssociated = false;
  bool _associationInProgress = false;
  int _presses = 0;
  String? _lastCommand;
  bool? _lastTapLocked;
  bool? _lastTapScreenOff;
  String? _error;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'trialStateChanged') _applyState(call.arguments);
    });
    _command('getTrialState');
  }

  void _applyState(dynamic value) {
    if (!mounted || value is! Map) return;
    setState(() {
      _waiting = value['waitingForEnd'] == true;
      _armed = value['armed'] == true || _waiting;
      _available = value['targetAvailable'] == true;
      _target = value['assistantTarget'] as String? ?? 'chatgpt';
      _geminiMode = value['geminiMode'] as String? ?? 'live';
      _deviceLocked = value['deviceLocked'] == true;
      _lastTapDeviceLocked = value['lastTapDeviceLocked'] as bool?;
      _liveAccessibility = value['liveAccessibilityEnabled'] == true;
      _hangUpAccess = value['hangUpAccessEnabled'] == true;
      _launchRequested = value['launchRequested'] == true;
      _launchNeedsUnlock = value['launchNeedsUnlock'] == true;
      _companionSupported = value['companionSupported'] == true;
      _companionAssociated = value['companionAssociated'] == true;
      _associationInProgress = value['associationInProgress'] == true;
      _presses = (value['receivedPresses'] as num?)?.toInt() ?? 0;
      _lastCommand = value['lastCommand'] as String?;
      _lastTapLocked = value['lastTapLocked'] as bool?;
      _lastTapScreenOff = value['lastTapScreenOff'] as bool?;
      _error = value['error'] as String?;
      _loading = false;
    });
  }

  Future<void> _command(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _applyState(await _channel.invokeMethod<dynamic>(method, arguments));
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = e.message ?? 'La commande Android a échoué.');
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _error = 'Cet essai nécessite un téléphone Android.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _busy = false;
        });
      }
    }
  }

  bool get _gemini => _target == 'gemini';
  String get _name => _gemini ? 'Gemini' : 'ChatGPT';

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Truchement · Lancement vocal')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Icon(Icons.record_voice_over, size: 64, color: cs.primary),
                  const SizedBox(height: 24),
                  if (_companionSupported && !_companionAssociated) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Associer les lunettes à Truchement',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Choisis tes lunettes déjà appairées, puis confirme '
                              'leur association avec Truchement dans Android. '
                              'Cette association permet de demander l’ouverture '
                              'de l’assistant depuis le tap en arrière-plan.',
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: _busy || _associationInProgress
                                  ? null
                                  : () => _command('associateGlasses'),
                              icon: const Icon(Icons.bluetooth),
                              label: Text(
                                _associationInProgress
                                    ? 'Confirmation Android en cours…'
                                    : 'Associer mes lunettes',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (_companionAssociated) ...[
                    const Text('Association Android des lunettes active.'),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    'Parler à $_name depuis tes lunettes',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'chatgpt', label: Text('ChatGPT')),
                      ButtonSegment(value: 'gemini', label: Text('Gemini')),
                    ],
                    selected: {_target},
                    onSelectionChanged: _busy || _armed
                        ? null
                        : (s) => _command('setAssistantTarget', {
                            'target': s.first,
                          }),
                  ),
                  if (_gemini) ...[
                    const SizedBox(height: 12),
                    DropdownButton<String>(
                      value: _geminiMode,
                      isExpanded: true,
                      onChanged: _busy || _armed
                          ? null
                          : (m) => _command('setAssistantTarget', {
                              'geminiMode': m,
                            }),
                      items: const [
                        DropdownMenuItem(
                          value: 'live',
                          child: Text('Gemini Live (conversation)'),
                        ),
                        DropdownMenuItem(
                          value: 'hands_free',
                          child: Text('Entrée 1 : mains libres (casque)'),
                        ),
                        DropdownMenuItem(
                          value: 'voice_command',
                          child: Text('Entrée 2 : commande vocale'),
                        ),
                        DropdownMenuItem(
                          value: 'assist',
                          child: Text('Entrée 3 : assistant'),
                        ),
                      ],
                    ),
                    if (_geminiMode == 'live' && !_liveAccessibility) ...[
                      const SizedBox(height: 8),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Pour lancer Live, Truchement touche le bouton « Gemini Live » '
                                'à ta place. Active « Truchement · Gemini Live » dans '
                                'Accessibilité → Applications installées.',
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () =>
                                          _command('openAccessibilitySettings'),
                                icon: const Icon(Icons.accessibility_new),
                                label: const Text('Ouvrir l’accessibilité'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 12),
                  Text(
                    _gemini
                        ? 'Connecte tes Ray-Ban Meta, arme le tap et attends le bip. '
                              'Gemini doit être l’assistant par défaut et autorisé sur l’écran de verrouillage. '
                              'Pour Live verrouillé, les lunettes doivent être un appareil de confiance (Extend Unlock).'
                        : 'Connecte tes Ray-Ban Meta, arme le tap et attends le bip. '
                              'Téléphone verrouillé, un tap demande d’abord le déverrouillage. '
                              'Si les lunettes sont un appareil de confiance (Extend Unlock), '
                              'ChatGPT vocal démarre sans code.',
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _deviceLocked
                        ? 'Appareil de confiance : inactif en ce moment.'
                        : 'Téléphone actuellement déverrouillé ou maintenu par un appareil de confiance.',
                  ),
                  const SizedBox(height: 24),
                  Text(
                    _available
                        ? '$_name est prêt à être ouvert.'
                        : 'L’entrée vocale $_name est indisponible sur ce téléphone.',
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    onPressed: _busy || _associationInProgress || !_available
                        ? null
                        : () => _command('startAssistantVoice'),
                    icon: const Icon(Icons.open_in_new),
                    label: Text('1. Tester $_name vocal'),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Vérifie que la conversation vocale démarre et que le son '
                    'passe par les lunettes, puis reviens dans Truchement.',
                  ),
                  if (!_hangUpAccess) ...[
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Pour raccrocher par double tap, Truchement utilise le bouton '
                              '« Raccrocher » de la notification d’appel. Active '
                              '« Truchement · Raccrocher » dans l’accès aux notifications.',
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => _command(
                                      'openNotificationAccessSettings',
                                    ),
                              icon: const Icon(Icons.call_end),
                              label: const Text(
                                'Ouvrir l’accès aux notifications',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _busy || _associationInProgress || !_available
                        ? null
                        : () => _command('setTrialArmed', {'armed': !_armed}),
                    icon: Icon(
                      _armed ? Icons.stop_circle_outlined : Icons.touch_app,
                    ),
                    label: Text(
                      _armed
                          ? 'Désarmer l’écoute du tap'
                          : '2. Armer le tap des lunettes',
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Un bref bip confirme l’armement. L’écoute reste active '
                    'écran verrouillé. Tu peux la désarmer depuis sa notification.',
                  ),
                  const SizedBox(height: 12),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _waiting
                          ? 'Conversation $_name en cours. Double tap pour raccrocher ; le tap se réarme ensuite (bip dans les lunettes).'
                          : _armed
                          ? 'Armé : un tap sur la branche ouvre $_name en mode vocal.'
                          : 'L’écoute du tap est désarmée.',
                      style: TextStyle(
                        color: _armed ? cs.primary : cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text('Appuis reçus : $_presses'),
                  if (_lastCommand != null) ...[
                    const SizedBox(height: 8),
                    Text('Dernière commande : $_lastCommand'),
                  ],
                  if (_lastTapLocked != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Dernier appui : ${_lastTapLocked! ? "téléphone verrouillé" : "téléphone déverrouillé"}'
                      '${_lastTapScreenOff == true ? " · écran éteint" : ""}'
                      '${_lastTapLocked! && _lastTapDeviceLocked == false ? " · appareil de confiance actif" : ""}.',
                    ),
                  ],
                  if (_launchRequested && _launchNeedsUnlock) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Appui reçu. Déverrouille le téléphone : ChatGPT vocal démarrera ensuite tout seul.',
                    ),
                  ],
                  if (_launchRequested && !_launchNeedsUnlock) ...[
                    const SizedBox(height: 12),
                    Text(
                      'Ouverture de $_name demandée. Après la conversation, '
                      'reviens ici et réarme le tap pour recommencer. '
                      'Si la conversation ne démarre pas, déverrouille le téléphone '
                      'pour vérifier si Android attend une confirmation.',
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Text(_error!, style: TextStyle(color: cs.error)),
                    ),
                  ],
                  const SizedBox(height: 24),
                  const Text(
                    'Utilise la zone tactile, sur le côté de la branche. '
                    'Le bouton photo/vidéo ne fait pas partie de cet essai.',
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => _command('getTrialState'),
                    child: const Text('Actualiser'),
                  ),
                ],
              ),
      ),
    );
  }
}
