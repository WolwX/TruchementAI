import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:truchement_ai/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('fr.geekvanlife.truchement/media_button');
  late Map<String, Object?> state;
  late List<MethodCall> calls;

  setUp(() {
    state = {
      'armed': false,
      'targetAvailable': true,
      'assistantTarget': 'chatgpt',
      'hangUpAccessEnabled': true,
      'receivedPresses': 0,
      'launchRequested': false,
      'error': null,
      'companionSupported': true,
      'companionAssociated': true,
    };
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'setTrialArmed') {
            state['armed'] = (call.arguments as Map)['armed'];
          }
          if (call.method == 'startAssistantVoice') {
            state['armed'] = false;
            state['launchRequested'] = true;
          }
          if (call.method == 'associateGlasses') {
            state['companionAssociated'] = true;
          }
          return Map<String, Object?>.from(state);
        });
  });

  // The launcher screen is a lazy ListView; a tall surface builds every control at once.
  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const TruchementApp());
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('starts disarmed without starting a conversation or the API', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('L’écoute du tap est désarmée.'),
      100,
    );
    expect(find.text('L’écoute du tap est désarmée.'), findsOneWidget);
    expect(calls.map((call) => call.method), ['getTrialState']);
  });

  testWidgets(
    'requires an explicit launch and reports a request, not a live call',
    (tester) async {
      await pumpApp(tester);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('1. Tester ChatGPT vocal'));
      await tester.tap(find.text('1. Tester ChatGPT vocal'));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'startAssistantVoice');
      await tester.scrollUntilVisible(
        find.textContaining('Ouverture de ChatGPT demandée.'),
        100,
      );
      expect(
        find.textContaining('Ouverture de ChatGPT demandée.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('can arm and disarm the glasses gesture', (tester) async {
    await pumpApp(tester);
    await tester.pumpAndSettle();
    final arm = find.text('2. Armer le tap des lunettes');
    await tester.ensureVisible(arm);
    await tester.tap(arm);
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'armed': true});
    await tester.tap(find.text('Désarmer l’écoute du tap'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'armed': false});
  });

  testWidgets('disables launch and arming when ChatGPT is unavailable', (
    tester,
  ) async {
    state['targetAvailable'] = false;
    await pumpApp(tester);
    await tester.pumpAndSettle();
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets(
    'shows a locked-screen tap from the service without launching twice',
    (tester) async {
      await pumpApp(tester);
      await tester.pumpAndSettle();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('trialStateChanged', {
                ...state,
                'receivedPresses': 1,
                'lastCommand': 'Lecture / pause',
                'lastTapLocked': true,
                'lastTapScreenOff': true,
                'launchNeedsUnlock': true,
                'launchRequested': true,
              }),
            ),
            null,
          );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.textContaining('Dernier appui : téléphone verrouillé'),
        100,
      );
      expect(
        find.text('Dernier appui : téléphone verrouillé · écran éteint.'),
        findsOneWidget,
      );
      expect(find.text('Appuis reçus : 1'), findsOneWidget);
      expect(calls.map((call) => call.method), ['getTrialState']);
    },
  );

  testWidgets('updates the armed screen when the service loses audio focus', (
    tester,
  ) async {
    state['armed'] = true;
    await pumpApp(tester);
    await tester.pumpAndSettle();
    const error =
        'Un autre son a pris la priorité. Reviens dans Truchement pour réarmer.';
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('trialStateChanged', {
              ...state,
              'armed': false,
              'error': error,
            }),
          ),
          null,
        );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text(error), 100);
    expect(find.text(error), findsOneWidget);
    expect(find.text('Désarmer l’écoute du tap'), findsNothing);
  });

  testWidgets('keeps disarm available while a conversation is in progress', (
    tester,
  ) async {
    state['waitingForEnd'] = true;
    await pumpApp(tester);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.textContaining('Conversation ChatGPT en cours.'),
      100,
    );
    expect(find.textContaining('Double tap pour raccrocher'), findsOneWidget);
    await tester.tap(find.text('Désarmer l’écoute du tap'));
    await tester.pumpAndSettle();
    expect(calls.last.arguments, {'armed': false});
  });

  testWidgets('asks for notification access needed to hang up by double tap', (
    tester,
  ) async {
    state['hangUpAccessEnabled'] = false;
    await pumpApp(tester);
    await tester.pumpAndSettle();
    final open = find.text('Ouvrir l’accès aux notifications');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(calls.last.method, 'openNotificationAccessSettings');
  });

  testWidgets('asks for the accessibility service before using Gemini Live', (
    tester,
  ) async {
    state['assistantTarget'] = 'gemini';
    state['geminiMode'] = 'live';
    state['liveAccessibilityEnabled'] = false;
    await pumpApp(tester);
    await tester.pumpAndSettle();
    final open = find.text('Ouvrir l’accessibilité');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(calls.last.method, 'openAccessibilitySettings');
  });

  testWidgets(
    'requests companion association only after the user chooses setup',
    (tester) async {
      state['companionAssociated'] = false;
      await pumpApp(tester);
      await tester.pumpAndSettle();
      expect(calls.map((call) => call.method), ['getTrialState']);
      await tester.ensureVisible(find.text('Associer mes lunettes'));
      await tester.tap(find.text('Associer mes lunettes'));
      await tester.pumpAndSettle();
      expect(calls.last.method, 'associateGlasses');
      await tester.scrollUntilVisible(
        find.text('Association Android des lunettes active.'),
        -100,
      );
      expect(
        find.text('Association Android des lunettes active.'),
        findsOneWidget,
      );
    },
  );
}
