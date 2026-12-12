import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'config/app_settings.dart';
import 'screens/settings_screen.dart';
import 'screens/voice_launcher_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TruchementApp());
}

class TruchementApp extends StatelessWidget {
  const TruchementApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Truchement AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1565C0),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const VoiceLauncherScreen(),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Écran principal (unique)
// ─────────────────────────────────────────────────────────────────────────────

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final AppController _ctrl = AppController();
  final ScrollController _scroll = ScrollController();
  final TextEditingController _textCtrl = TextEditingController();
  bool _hasText = false;

  /// Channel natif Android → Flutter pour les boutons media Bluetooth
  /// (lunettes Ray-Ban Meta, casques, etc.).
  static const _mediaChannel =
      MethodChannel('fr.geekvanlife.truchement/media_button');

  @override
  void initState() {
    super.initState();
    _ctrl.initialize();
    _ctrl.addListener(_onStateChanged);
    _textCtrl.addListener(() {
      final has = _textCtrl.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
    // Écoute les appuis sur les boutons media Bluetooth
    _mediaChannel.setMethodCallHandler(_onMediaButton);
  }

  /// Réception d'un appui bouton media depuis Android.
  /// - Idle            → démarre la conversation vocale
  /// - Tout autre état → annule l'action en cours
  Future<void> _onMediaButton(MethodCall call) async {
    if (call.method != 'mediaButtonPressed') return;
    if (_ctrl.status == AppStatus.idle) {
      _ctrl.startConversation();
    } else {
      _ctrl.cancelCurrentAction();
    }
  }

  @override
  void dispose() {
    _mediaChannel.setMethodCallHandler(null);
    _ctrl.removeListener(_onStateChanged);
    _ctrl.dispose();
    _scroll.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _openSettings() async {
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SettingsScreen(settings: _ctrl.settings),
      ),
    );
    // Recharge toujours : les settings peuvent avoir été sauvegardés via
    // le bouton "Enregistrer" OU via le retour arrière (PopScope auto-save).
    await _ctrl.reloadSettings();
  }

  void _sendText() {
    final text = _textCtrl.text.trim();
    if (text.isEmpty) return;
    _textCtrl.clear();
    _ctrl.sendTextMessage(text);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _ctrl,
      builder: (context, _) {
        if (!_ctrl.isReady) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return _buildScreen(context);
      },
    );
  }

  Widget _buildScreen(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isRealtime = _ctrl.settings.mode == ConversationMode.realtime;

    return Scaffold(
      backgroundColor: cs.surface,
      // ── AppBar ─────────────────────────────────────────────────────────────
      appBar: AppBar(
        backgroundColor: cs.surfaceContainerHighest,
        titleSpacing: 16,
        title: Row(
          children: [
            const Text('Truchement AI',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 18)),
            const SizedBox(width: 10),
            _ModeBadge(
              isRealtime: isRealtime,
              sessionActive: _ctrl.realtimeSessionActive,
            ),
          ],
        ),
        actions: [
          if (_ctrl.status != AppStatus.idle)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Center(
                child: _StatusChip(
                  status: _ctrl.status,
                  label: _ctrl.statusLabel,
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Nouvelle conversation',
            onPressed: _ctrl.messages.isEmpty ? null : _ctrl.clearHistory,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Paramètres',
            onPressed: _openSettings,
          ),
        ],
      ),
      body: Column(
        children: [
          // ── Zone de messages ───────────────────────────────────────────────
          Expanded(
            child: _ctrl.messages.isEmpty
                ? _EmptyState(isRealtime: isRealtime, status: _ctrl.status)
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(
                        vertical: 12, horizontal: 6),
                    itemCount: _ctrl.messages.length,
                    itemBuilder: (ctx, i) =>
                        _ChatBubble(message: _ctrl.messages[i]),
                  ),
          ),

          // ── Bandeau d'erreur ───────────────────────────────────────────────
          if (_ctrl.errorMessage != null)
            _ErrorBanner(
              message: _ctrl.errorMessage!,
              onDismiss: () {
                _ctrl.errorMessage = null;
                // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
                _ctrl.notifyListeners();
              },
            ),

          // ── Barre de saisie + boutons ──────────────────────────────────────
          _InputBar(
            textCtrl: _textCtrl,
            hasText: _hasText,
            ctrl: _ctrl,
            isRealtime: isRealtime,
            onSendText: _sendText,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Barre de saisie
// ─────────────────────────────────────────────────────────────────────────────

class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.textCtrl,
    required this.hasText,
    required this.ctrl,
    required this.isRealtime,
    required this.onSendText,
  });

  final TextEditingController textCtrl;
  final bool hasText;
  final AppController ctrl;
  final bool isRealtime;
  final VoidCallback onSendText;

  bool get _canInteract => ctrl.status == AppStatus.idle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          border: Border(top: BorderSide(color: cs.outlineVariant, width: 0.5)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Ligne 1 : champ texte + bouton envoi ──────────────────────
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: textCtrl,
                    enabled: _canInteract || isRealtime,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => onSendText(),
                    decoration: InputDecoration(
                      hintText: 'Écrire un message…',
                      hintStyle:
                          TextStyle(color: cs.onSurface.withAlpha(100)),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      filled: true,
                      fillColor: cs.surfaceContainerHigh,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: BorderSide.none,
                      ),
                      isDense: true,
                    ),
                    style: TextStyle(fontSize: 15, color: cs.onSurface),
                    maxLines: 3,
                    minLines: 1,
                  ),
                ),
                const SizedBox(width: 8),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: hasText
                      ? IconButton.filled(
                          key: const ValueKey('send'),
                          icon: const Icon(Icons.send_rounded),
                          onPressed: onSendText,
                          style: IconButton.styleFrom(
                            backgroundColor: cs.primary,
                            foregroundColor: cs.onPrimary,
                          ),
                        )
                      : const SizedBox(width: 48, key: ValueKey('empty')),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // ── Ligne 2 : bouton vocal / session / stop ────────────────────
            isRealtime
                ? _RealtimeButton(ctrl: ctrl)
                : _StandardMicButton(ctrl: ctrl),
          ],
        ),
      ),
    );
  }
}

// ── Bouton micro (mode standard) ─────────────────────────────────────────────
// Comportement :
//   idle      → "Parler"       : lance l'écoute
//   listening → "Annuler"      : abandonne l'écoute sans envoyer
//   thinking  → "Annuler"      : abandonne la requête API en cours
//   speaking  → "Arrêter"      : coupe la lecture TTS immédiatement

class _StandardMicButton extends StatelessWidget {
  const _StandardMicButton({required this.ctrl});
  final AppController ctrl;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    switch (ctrl.status) {
      // ── Idle : lancer l'écoute ─────────────────────────────────────────
      case AppStatus.idle:
        return _fullButton(
          onPressed: ctrl.startConversation,
          icon: Icons.mic,
          label: 'Parler',
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
        );

      // ── Écoute en cours : affiche ce qui a été capté + bouton Annuler ─
      case AppStatus.listening:
        return _fullButton(
          onPressed: ctrl.cancelCurrentAction,
          icon: Icons.mic_off,
          label: 'Annuler l\'écoute',
          style: FilledButton.styleFrom(
            backgroundColor: cs.secondaryContainer,
            foregroundColor: cs.onSecondaryContainer,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
        );

      // ── Traitement API : bouton Annuler ───────────────────────────────
      case AppStatus.thinking:
        return _fullButton(
          onPressed: ctrl.cancelCurrentAction,
          icon: Icons.cancel_outlined,
          label: 'Annuler',
          style: FilledButton.styleFrom(
            backgroundColor: cs.secondaryContainer,
            foregroundColor: cs.onSecondaryContainer,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
        );

      // ── Réponse vocale : bouton Stop (rouge) ──────────────────────────
      case AppStatus.speaking:
        return _fullButton(
          onPressed: ctrl.cancelCurrentAction,
          icon: Icons.stop_circle_outlined,
          label: 'Arrêter',
          style: FilledButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
        );
    }
  }

  Widget _fullButton({
    required VoidCallback onPressed,
    required IconData icon,
    required String label,
    required ButtonStyle style,
  }) =>
      SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 22),
          label: Text(label,
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          style: style,
        ),
      );
}

// ── Bouton session Realtime ───────────────────────────────────────────────────

class _RealtimeButton extends StatelessWidget {
  const _RealtimeButton({required this.ctrl});
  final AppController ctrl;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = ctrl.realtimeSessionActive;

    return SizedBox(
      width: double.infinity,
      child: active
          ? FilledButton.icon(
              onPressed: ctrl.toggleRealtimeSession,
              icon: const Icon(Icons.stop_circle_outlined, size: 22),
              label: const Text(
                'Arrêter la session',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
            )
          : FilledButton.icon(
              onPressed: ctrl.toggleRealtimeSession,
              icon: const Icon(Icons.record_voice_over, size: 22),
              label: const Text(
                'Démarrer la session',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
              ),
            ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Bulle de chat — long press pour copier
// ─────────────────────────────────────────────────────────────────────────────

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isUser = message.isUser;

    final bubbleColor =
        isUser ? cs.primaryContainer : cs.surfaceContainerHigh;
    final textColor =
        isUser ? cs.onPrimaryContainer : cs.onSurface;

    final radius = BorderRadius.only(
      topLeft: const Radius.circular(18),
      topRight: const Radius.circular(18),
      bottomLeft: Radius.circular(isUser ? 18 : 4),
      bottomRight: Radius.circular(isUser ? 4 : 18),
    );

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: message.content.isEmpty
            ? null
            : () {
                Clipboard.setData(ClipboardData(text: message.content));
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    const SnackBar(
                      content: Text('Copié dans le presse-papier'),
                      duration: Duration(seconds: 2),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
              },
        child: Container(
          constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.78),
          margin: EdgeInsets.only(
            top: 3,
            bottom: 3,
            left: isUser ? 52 : 8,
            right: isUser ? 8 : 52,
          ),
          padding:
              const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
          decoration:
              BoxDecoration(color: bubbleColor, borderRadius: radius),
          child: _BubbleContent(message: message, textColor: textColor),
        ),
      ),
    );
  }
}

class _BubbleContent extends StatelessWidget {
  const _BubbleContent({required this.message, required this.textColor});

  final ChatMessage message;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    if (message.isStreaming && message.content.isEmpty) {
      return _LoadingDots(color: textColor);
    }
    final display =
        message.isStreaming ? '${message.content}▌' : message.content;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!message.isUser)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              'Truchement',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: textColor.withAlpha(160),
                letterSpacing: 0.5,
              ),
            ),
          ),
        Text(display,
            style: TextStyle(fontSize: 15, color: textColor, height: 1.4)),
        const SizedBox(height: 2),
        Text(
          _fmt(message.timestamp),
          style: TextStyle(fontSize: 10, color: textColor.withAlpha(100)),
        ),
      ],
    );
  }

  String _fmt(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
}

// ─────────────────────────────────────────────────────────────────────────────
// Indicateurs
// ─────────────────────────────────────────────────────────────────────────────

class _ModeBadge extends StatelessWidget {
  const _ModeBadge({required this.isRealtime, required this.sessionActive});

  final bool isRealtime;
  final bool sessionActive;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (!isRealtime) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: sessionActive
            ? Colors.greenAccent.withAlpha(30)
            : cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: sessionActive
              ? Colors.greenAccent.withAlpha(150)
              : cs.outlineVariant,
        ),
      ),
      child: Text(
        sessionActive ? '⏺ Temps réel' : 'Temps réel',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: sessionActive ? Colors.greenAccent : cs.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status, required this.label});

  final AppStatus status;
  final String label;

  Color _color(ColorScheme cs) {
    switch (status) {
      case AppStatus.idle:      return cs.outline;
      case AppStatus.listening: return Colors.redAccent;
      case AppStatus.thinking:  return Colors.orangeAccent;
      case AppStatus.speaking:  return Colors.greenAccent;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = _color(cs);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withAlpha(30),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withAlpha(120)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 11, color: c)),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// État vide
// ─────────────────────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.isRealtime, required this.status});

  final bool isRealtime;
  final AppStatus status;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    String msg;
    if (isRealtime) {
      msg = status == AppStatus.listening
          ? 'Session active — parlez naturellement'
          : 'Démarrez une session pour converser en temps réel';
    } else {
      msg = 'Appuyez sur Parler ou écrivez un message';
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isRealtime ? Icons.record_voice_over : Icons.mic_none,
            size: 60,
            color: cs.outline,
          ),
          const SizedBox(height: 14),
          Text(
            msg,
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 15),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Points de chargement animés
// ─────────────────────────────────────────────────────────────────────────────

class _LoadingDots extends StatefulWidget {
  const _LoadingDots({required this.color});
  final Color color;

  @override
  State<_LoadingDots> createState() => _LoadingDotsState();
}

class _LoadingDotsState extends State<_LoadingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 900))
      ..repeat();
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final step = (_anim.value * 3).floor();
        return Text(
          ['●○○', '○●○', '○○●'][step],
          style: TextStyle(fontSize: 16, color: widget.color, letterSpacing: 4),
        );
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Bandeau d'erreur
// ─────────────────────────────────────────────────────────────────────────────

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onDismiss});
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        Icon(Icons.error_outline, size: 18, color: cs.onErrorContainer),
        const SizedBox(width: 8),
        Expanded(
            child: Text(message,
                style:
                    TextStyle(fontSize: 13, color: cs.onErrorContainer))),
        IconButton(
          icon: Icon(Icons.close, size: 18, color: cs.onErrorContainer),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          onPressed: onDismiss,
        ),
      ]),
    );
  }
}
