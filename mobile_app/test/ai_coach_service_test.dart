import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whoop_companion/integrations/ai_coach_service.dart';

void main() {
  test('persists OpenAI key through injected secure storage and sends summary',
      () async {
    final secrets = <String, String>{};
    var sentBody = <String, dynamic>{};
    final service = AiCoachService(
      client: MockClient((request) async {
        expect(request.url.host, 'api.openai.com');
        expect(request.headers['Authorization'], 'Bearer sk-test-key-123456');
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'Take an easy day and prioritize sleep.'}
              }
            ]
          }),
          200,
        );
      }),
      readSecret: (key) async => secrets[key],
      writeSecret: (key, value) async => secrets[key] = value,
      deleteSecret: (key) async => secrets.remove(key),
    );

    await service.saveApiKey(AiCoachProvider.openAI, ' sk-test-key-123456 ');
    expect(await service.hasApiKey(AiCoachProvider.openAI), isTrue);
    final response = await service.ask(
      provider: AiCoachProvider.openAI,
      question: 'Should I do intervals today?',
      fourteenDaySummary: {
        'daily': [
          {'recoveryPct': 32, 'hrvRmssdMs': 28}
        ],
      },
    );

    expect(response, 'Take an easy day and prioritize sleep.');
    expect(sentBody['model'], 'gpt-4o-mini');
    expect(sentBody['messages'][0]['content'], contains('recoveryPct'));
    expect(sentBody['messages'][1]['content'], 'Should I do intervals today?');
    await service.deleteApiKey(AiCoachProvider.openAI);
    expect(await service.hasApiKey(AiCoachProvider.openAI), isFalse);
    service.close();
  });

  test('supports Anthropic message response shape', () async {
    final service = AiCoachService(
      client: MockClient((request) async {
        expect(request.url.host, 'api.anthropic.com');
        expect(request.headers['x-api-key'], 'anthropic-test-key');
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'Keep the effort conversational.'}
            ]
          }),
          200,
        );
      }),
      readSecret: (key) async =>
          key == 'anthropic_api_key' ? 'anthropic-test-key' : null,
    );

    final answer = await service.ask(
      provider: AiCoachProvider.anthropic,
      question: 'How hard should my run be?',
      fourteenDaySummary: const {},
    );
    expect(answer, 'Keep the effort conversational.');
    service.close();
  });

  test('surfaces provider HTTP errors without echoing credentials', () async {
    final service = AiCoachService(
      client: MockClient((request) async => http.Response('secret body', 401)),
      readSecret: (key) async => 'private-test-api-key',
    );

    await expectLater(
      service.ask(
        provider: AiCoachProvider.openAI,
        question: 'Question',
        fourteenDaySummary: const {},
      ),
      throwsA(
        isA<AiCoachRequestException>()
            .having((error) => error.message, 'message', contains('401'))
            .having((error) => error.message, 'message',
                isNot(contains('private-test-api-key'))),
      ),
    );
    service.close();
  });
}
