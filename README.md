# Truchement AI

Passerelle Android entre des lunettes Ray-Ban Meta et un assistant IA vocal déjà installé sur le téléphone : **ChatGPT** (appel vocal) ou **Gemini Live**. On arme Truchement une fois ; ensuite, téléphone verrouillé ou non, les gestes sur la branche des lunettes décrochent et raccrochent l’assistant, en boucle.

Matériel de validation : Samsung SM-S918B (Android API 36, One UI), ChatGPT 1.2026.293, application Google/Gemini à jour, Ray-Ban Meta « RB Meta 02VT ». Validé par l’utilisateur le 28 octobre 2026, sauf mention contraire.

## Fonctionnement

| Geste | Truchement armé (bip entendu) | Pendant une conversation |
| --- | --- | --- |
| Tap simple | Ouvre l’appel vocal ChatGPT ou Gemini Live | Ignoré |
| Double tap | Compté, sans action | Raccroche |
| Glissement | Volume Android (non intercepté) | Volume Android |

Cycle : **armer → bip → tap → conversation → double tap (ou « raccroche » à la voix) → bip de réarmement → tap…** jusqu’à « Désarmer » (application ou notification).

## Mise en place sur le téléphone

À faire une fois, dans cet ordre :

1. **Associer les lunettes** dans Truchement (CompanionDeviceManager). Sans association, Android bloque l’ouverture d’une autre application depuis l’arrière-plan (`BAL_BLOCK`).
2. **Lunettes en appareil de confiance** : Paramètres → Écran de verrouillage et AOD → Paramètres de verrouillage sécurisé → Extend Unlock → Appareils de confiance → Ray-Ban Meta. Indispensable pour l’usage verrouillé : ChatGPT et Gemini Live refusent tous deux de démarrer leur voix sur un appareil verrouillé. Tant que les lunettes sont connectées, le téléphone reste déverrouillable sans code (après un premier déverrouillage ; portée Bluetooth ≈ 10 m).
3. **Gemini** : assistant numérique par défaut et autorisé sur l’écran de verrouillage. Dans Truchement, choisir *Gemini Live (conversation)* puis activer le service d’accessibilité **Truchement · Gemini Live**.
4. **Raccrocher par double tap** : activer **Truchement · Raccrocher** dans l’accès aux notifications.
5. Si un interrupteur est grisé (application installée hors Play Store) : Infos de l’application Truchement → ⋮ → *Autoriser les paramètres restreints*.

Ne pas ajouter Truchement au raccourci d’accessibilité (volume haut + bas) : seul l’interrupteur du service est nécessaire.

## Architecture Android

Tout le fonctionnement en arrière-plan est natif (Kotlin, `android/app/src/main/kotlin/fr/geekvanlife/truchement_ai/`) ; Flutter ne sert qu’à l’écran de réglage ([lib/screens/voice_launcher_screen.dart](lib/screens/voice_launcher_screen.dart)) via le canal `fr.geekvanlife.truchement/media_button`.

- **VoiceTriggerService** — service au premier plan (`mediaPlayback`) qui porte la MediaSession, l’état et la boucle armé → conversation → réarmement.
  - Réception des gestes : Android donne les touches média Bluetooth à la dernière application ayant réellement joué du son. D’où **MediaButtonAudio** : bip de 180 ms puis boucle silencieuse, avec priorité audio. Déclarer `PLAYING` seul ne suffit pas.
  - Lancement : tap (`KEYCODE_MEDIA_PLAY_PAUSE`/`PLAY`/`PAUSE`, code 127) → ouverture de l’assistant. Le vrai événement média et l’association compagnon autorisent ce lancement depuis l’arrière-plan (`BAL_ALLOW_ALLOWLISTED_COMPONENT`).
  - Pendant la conversation : session silencieuse **sans** priorité audio pour ne pas couper l’assistant, réaffirmée chaque seconde (l’assistant reprend les touches média à chaque prise de parole). Double tap = `KEYCODE_MEDIA_NEXT` (87) → raccrocher.
  - Fin de conversation : plus aucun micro actif (hors source HOTWORD) **et** mode audio revenu à `MODE_NORMAL`, pendant 2,5 s, le temps que la liaison Bluetooth repasse d’appel à média. Puis réarmement avec bip. Sans micro ouvert dans les 30 s (lancement annulé), réarmement aussi.
- **UnlockTrampolineActivity** — ChatGPT verrouillé : activité invisible `showWhenLocked` qui demande `requestDismissKeyguard`, puis ouvre ChatGPT. Avec l’appareil de confiance, aucun code n’est demandé.
- **GeminiLiveAccessibilityService** — limité au paquet Google. Après un tap, touche « Open Gemini Live » (`assistant_robin_input_voice_chat_button`) dans la bulle Gemini ; au double tap, touche « Arrêter le mode Live ».
- **CallNotificationListener** — au double tap, déclenche l’action « Raccrocher » de la notification d’appel de ChatGPT (fonctionne écran éteint).
- **GlassesAssociation** — association CompanionDeviceManager avec un appareil déjà appairé, sans nouvel appairage.

### Points d’entrée des assistants

| Assistant | Ouverture | Raccrocher | Fin détectée par |
| --- | --- | --- | --- |
| ChatGPT | `ACTION_VIEW https://chatgpt.com/voice`, paquet `com.openai.chatgpt` (trampoline si verrouillé) | Action « Raccrocher » de la notification `voice_mode_ongoing` | Micro `VOICE_COMMUNICATION` + `MODE_IN_COMMUNICATION` |
| Gemini Live | `RecognizerIntent.ACTION_VOICE_SEARCH_HANDS_FREE` (+ `EXTRA_SECURE`), puis bouton « Open Gemini Live » | Bouton « Arrêter le mode Live » (pas de notification d’appel) | Micro `VOICE_RECOGNITION` |

Gemini propose aussi, pour comparaison, les entrées *mains libres* (requête vocale simple), *commande vocale* et *assistant*.

Aucun de ces points d’entrée n’est une API publique : liens, libellés et identifiants de boutons peuvent changer avec une mise à jour de ChatGPT ou de Gemini. Ce qui a été écarté :
- ChatGPT `ACTION_ASSIST` (AssistantProxyActivity) vérifie lui-même le verrouillage ; l’activité vocale interne n’est pas exportée.
- Gemini Live n’a pas de lien public. Le lien interne du widget (`bard.google.com/android?source=bardshell&feature=liveconv`) n’ouvre Live que lorsqu’il vient de l’application Gemini elle-même.
- La bulle réduite de Gemini Live n’est pas visible par l’accessibilité.

## Limites connues

- **Double tap pendant un appel ChatGPT** : fonctionnel mais instable lors des premiers essais (l’assistant reprend les touches média). Correction par réaffirmation de la session installée, à valider.
- **Gemini Live réduit en bulle** : « Arrêter le mode Live » n’est pas accessible ; le journal indique alors `gemini_live_stop_missing`. Live s’arrête aussi seul après environ 60 s de silence.
- Le bip de réarmement reprend la priorité audio et interrompt une musique en cours.
- Glissement de volume et bouton photo/vidéo : non interceptés.
- Usage personnel : accessibilité, accès aux notifications et Extend Unlock élargissent les droits de l’application et l’accès au téléphone pendant que les lunettes sont connectées.

## Diagnostic

```powershell
adb logcat -s TruchementVoice
```

Étapes attendues : `media_press code=127` → `voice_launch_requested` (→ `trampoline_voice_started` pour ChatGPT verrouillé, `gemini_live_button_clicked` pour Gemini) → `call_listening_started` → `call_press code=87` → `hang_up_sent` / `gemini_live_stop_clicked` → `rearmed after_conversation=true`.

Utiles aussi : `adb shell dumpsys media_session` (« Media button session is … »), `adb shell dumpsys audio` (mode audio, micros actifs), `adb shell dumpsys trust` (`trustState=TRUSTED` avec les lunettes).

L’écran affiche le compteur d’appuis, la dernière commande, l’état verrouillé/écran éteint/appareil de confiance du dernier appui et les erreurs. Aucun contenu de conversation n’est enregistré.

## Développement

```powershell
flutter analyze
flutter test
flutter build apk --debug
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

Une réinstallation arrête le service : réarmer ensuite dans l’application. Les autorisations (association, accessibilité, notifications) sont conservées.

`tools/Inspect-ChatGptVoice.ps1` inspecte en lecture seule l’APK ChatGPT installé (résultats dans `build/voice-trial/`).

Les anciens écrans et services du prototype par API OpenAI (`lib/services/`, `RealtimeService`) restent dans le code mais sont inactifs ; l’écran d’accueil est le lanceur vocal. Le fichier `.env` local n’est pas embarqué dans l’APK.
