import 'package:flutter/material.dart';

import '../config/ai_config.dart';
import '../config/app_settings.dart';

/// Écran des paramètres.
/// Retourne [true] si les settings ont été modifiés (le contrôleur doit se recharger).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.settings});

  final AppSettings settings;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late AppSettings _settings;
  late final TextEditingController _promptCtrl;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings.copyWith();
    _promptCtrl = TextEditingController(text: _settings.systemPrompt);
    _promptCtrl.addListener(() {
      if (!_dirty) setState(() => _dirty = true);
    });
  }

  @override
  void dispose() {
    _promptCtrl.dispose();
    super.dispose();
  }

  void _update(AppSettings updated) {
    setState(() {
      _settings = updated;
      _dirty = true;
    });
  }

  /// Fusionne le texte du champ prompt dans _settings avant de sauvegarder.
  AppSettings _merge() {
    final text = _promptCtrl.text.trim();
    return _settings.copyWith(
      systemPrompt: text.isEmpty ? AiConfig.systemPrompt : text,
    );
  }

  Future<void> _save() async {
    await _merge().save();
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return PopScope(
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop && _dirty) await _merge().save();
      },
      child: Scaffold(
        backgroundColor: cs.surface,
        appBar: AppBar(
          title: const Text('Paramètres'),
          backgroundColor: cs.surfaceContainerHighest,
          actions: [
            TextButton(
              onPressed: _save,
              child: const Text('Enregistrer'),
            ),
          ],
        ),
        body: ListView(
          children: [
            // ── Section : Mode de conversation ─────────────────────────────
            _SectionHeader(title: 'Mode de conversation'),

            _ModeCard(
              selected: _settings.mode == ConversationMode.standard,
              title: 'Standard',
              subtitle:
                  'Tap → écoute → GPT-4o (texte) → TTS locale.\n'
                  'Latence faible, coût minimal.',
              icon: Icons.mic,
              onTap: () => _update(
                _settings.copyWith(mode: ConversationMode.standard),
              ),
            ),

            _ModeCard(
              selected: _settings.mode == ConversationMode.realtime,
              title: 'Temps réel',
              subtitle:
                  'Session continue via l\'API Realtime OpenAI.\n'
                  'Voix naturelle, interruptions possibles,\n'
                  'VAD serveur intégré.',
              icon: Icons.record_voice_over,
              onTap: () => _update(
                _settings.copyWith(mode: ConversationMode.realtime),
              ),
            ),

            const SizedBox(height: 8),
            Divider(indent: 16, endIndent: 16, color: cs.outlineVariant),

            // ── Section : Voix (Realtime uniquement) ──────────────────────
            _SectionHeader(
              title: 'Voix — mode Temps réel',
              subtitle: 'Uniquement utilisé en mode Temps réel',
            ),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: AiConfig.realtimeVoices.map((voice) {
                  final selected = _settings.realtimeVoice == voice;
                  return ChoiceChip(
                    label: Text(voice),
                    selected: selected,
                    onSelected: (_) => _update(
                      _settings.copyWith(realtimeVoice: voice),
                    ),
                    selectedColor: cs.primaryContainer,
                    labelStyle: TextStyle(
                      color: selected
                          ? cs.onPrimaryContainer
                          : cs.onSurface,
                      fontWeight: selected
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                  );
                }).toList(),
              ),
            ),

            const SizedBox(height: 8),
            Divider(indent: 16, endIndent: 16, color: cs.outlineVariant),

            // ── Section : Vitesse TTS ──────────────────────────────────────
            _SectionHeader(
              title: 'Vitesse de lecture',
              subtitle: 'Mode standard uniquement',
            ),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text('Lente',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurfaceVariant)),
                  Expanded(
                    child: Slider(
                      value: _settings.ttsSpeechRate,
                      min: 0.3,
                      max: 0.9,
                      divisions: 6,
                      label: _settings.ttsSpeechRate.toStringAsFixed(1),
                      onChanged: (v) =>
                          _update(_settings.copyWith(ttsSpeechRate: v)),
                    ),
                  ),
                  Text('Rapide',
                      style: TextStyle(
                          fontSize: 12, color: cs.onSurfaceVariant)),
                ],
              ),
            ),

            const SizedBox(height: 8),
            Divider(indent: 16, endIndent: 16, color: cs.outlineVariant),

            // ── Section : System prompt ────────────────────────────────────
            _SectionHeader(
              title: 'Personnalité de l\'assistant',
              subtitle:
                  'Instructions système envoyées à chaque conversation.\n'
                  'Laissez vide pour revenir au prompt par défaut.',
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: TextField(
                controller: _promptCtrl,
                maxLines: 5,
                minLines: 3,
                decoration: InputDecoration(
                  hintText: AiConfig.systemPrompt,
                  hintStyle: TextStyle(
                      color: cs.onSurface.withAlpha(80), fontSize: 13),
                  filled: true,
                  fillColor: cs.surfaceContainerHigh,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: cs.outlineVariant),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: cs.outlineVariant),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: cs.primary, width: 2),
                  ),
                  contentPadding: const EdgeInsets.all(12),
                ),
                style: TextStyle(
                    fontSize: 13, color: cs.onSurface, height: 1.4),
              ),
            ),

            // Bouton reset prompt
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () {
                    _promptCtrl.text = AiConfig.systemPrompt;
                    setState(() => _dirty = true);
                  },
                  icon: const Icon(Icons.restart_alt, size: 16),
                  label: const Text('Réinitialiser',
                      style: TextStyle(fontSize: 13)),
                ),
              ),
            ),

            Divider(indent: 16, endIndent: 16, color: cs.outlineVariant),

            // ── Section : Infos ────────────────────────────────────────────
            _SectionHeader(title: 'Informations'),

            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Modèle de chat'),
              subtitle: Text(AiConfig.openAiChatModel),
            ),
            ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: const Text('Modèle Realtime'),
              subtitle: const Text('gpt-4o-realtime-preview'),
            ),

            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Widgets internes
// ─────────────────────────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: cs.primary,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.selected,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final bool selected;
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: selected ? cs.primaryContainer : cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? cs.primary : cs.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              icon,
              color: selected ? cs.primary : cs.onSurfaceVariant,
              size: 28,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: selected ? cs.onPrimaryContainer : cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: selected
                          ? cs.onPrimaryContainer.withAlpha(200)
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle, color: cs.primary, size: 22),
          ],
        ),
      ),
    );
  }
}
