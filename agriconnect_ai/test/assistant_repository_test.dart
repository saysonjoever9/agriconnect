import 'dart:convert';

import 'package:agriconnect_ai/core/network/api_exception.dart';
import 'package:agriconnect_ai/data/local/app_database.dart';
import 'package:agriconnect_ai/data/repositories/assistant_repository.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/test_support.dart';

void main() {
  late AppDatabase db;
  late List<Map<String, dynamic>> bodies;

  setUp(() {
    db = AppDatabase.memory();
    bodies = [];
  });

  tearDown(() async {
    await db.close();
  });

  Map<String, dynamic> answerBody({
    String answer = 'Water early in the morning.',
    String provider = 'knowledge_base',
    Object? sources = const [
      {'title': 'Water-smart rice irrigation', 'guide_id': 'water-smart-rice'}
    ],
  }) =>
      {
        'answer': answer,
        'provider': provider,
        'sources': sources,
        'disclaimer': 'General guidance only.',
      };

  test('offline question is saved immediately as queued without any HTTP call', () async {
    var calls = 0;
    final api = apiWith((request) async {
      calls++;
      return jsonResponse(answerBody());
    });
    final repo = AssistantRepository(db, api);

    final outcome = await repo.sendMessage('  When should I water?  ', online: false, lowData: false);
    expect(outcome, AssistantSendOutcome.queued);
    expect(calls, 0);
    final queued = await repo.queuedMessages();
    expect(queued, hasLength(1));
    expect(queued.single.content, 'When should I water?');
    expect(queued.single.role, 'user');
    expect(queued.single.provider, 'queued');
    expect(await repo.getMessages(), hasLength(1));
    api.dispose();
  });

  test('blank questions are ignored', () async {
    final api = apiWith((request) async => jsonResponse(answerBody()));
    final repo = AssistantRepository(db, api);
    final outcome = await repo.sendMessage('   ', online: true, lowData: false);
    expect(outcome, AssistantSendOutcome.queued);
    expect(await repo.getMessages(), isEmpty);
    api.dispose();
  });

  test('online question sends message, history and farm context, and persists the cited answer', () async {
    final api = apiWith((request) async {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      expect(request.url.path, '/api/v1/assistant/chat');
      return jsonResponse(
        bodies.length == 1
            ? answerBody()
            : answerBody(answer: 'Apply urea after rain.', provider: 'openai', sources: null),
      );
    });
    final repo = AssistantRepository(db, api);

    final first = await repo.sendMessage(
      'When should I water my rice?',
      online: true,
      lowData: false,
      farmContext: 'Farm: Riverside (2 ha), Rice planted 2026-05-01',
    );
    expect(first, AssistantSendOutcome.answered);
    expect(bodies, hasLength(1));
    expect(bodies[0]['message'], 'When should I water my rice?');
    expect(bodies[0]['history'], isEmpty);
    expect(bodies[0]['farm_context'], contains('Riverside'));

    var messages = await repo.getMessages();
    expect(messages, hasLength(2));
    expect(messages[0].role, 'user');
    expect(messages[0].provider, isNull, reason: 'no longer marked as queued');
    expect(messages[1].role, 'assistant');
    expect(messages[1].content, 'Water early in the morning.');
    expect(messages[1].provider, 'knowledge_base');
    expect(messages[1].createdAt.isAfter(messages[0].createdAt), isTrue);
    final sources = AssistantRepository.parseSources(messages[1].sourcesJson);
    expect(sources.single['guide_id'], 'water-smart-rice');

    final second = await repo.sendMessage('And fertilizer?', online: true, lowData: false, farmContext: 'Farm: Riverside');
    expect(second, AssistantSendOutcome.answered);
    expect(bodies, hasLength(2));
    final history = (bodies[1]['history'] as List).cast<Map<String, dynamic>>();
    expect(history.map((m) => m['role']).toList(), ['user', 'assistant']);
    expect(history.first['content'], 'When should I water my rice?');
    expect(history.last['content'], 'Water early in the morning.');

    messages = await repo.getMessages();
    expect(messages.map((m) => m.role).toList(), ['user', 'assistant', 'user', 'assistant']);
    expect(messages.last.provider, 'openai');
    expect(messages.last.sourcesJson, isNull);
    expect(await repo.queuedMessages(), isEmpty);
    api.dispose();
  });

  test('Low Data Mode sends text only: no farm context and no history', () async {
    final api = apiWith((request) async {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      return jsonResponse(answerBody());
    });
    final repo = AssistantRepository(db, api);
    await repo.sendMessage('First question', online: true, lowData: false);
    await repo.sendMessage(
      'Second question in Low Data Mode',
      online: true,
      lowData: true,
      farmContext: 'Farm: Should not be sent',
    );
    expect(bodies, hasLength(2));
    final low = bodies.last;
    expect(low['message'], 'Second question in Low Data Mode');
    expect(low.containsKey('farm_context'), isFalse);
    expect(low['history'], isEmpty);
    api.dispose();
  });

  test('normal mode history is capped at the newest six messages, in chronological order', () async {
    final api = apiWith((request) async {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
      return jsonResponse(answerBody(answer: 'Answer'));
    });
    final repo = AssistantRepository(db, api);
    // Use a tiny fixed clock difference so ordering is deterministic.
    final base = DateTime.utc(2026, 6, 1, 8);
    for (var i = 0; i < 4; i++) {
      await db.into(db.chatMessages).insert(
            ChatMessagesCompanion.insert(
              id: 'user-$i',
              role: 'user',
              content: 'Question $i',
              provider: const Value(null),
              createdAt: base.add(Duration(minutes: i * 2)),
            ),
          );
      await db.into(db.chatMessages).insert(
            ChatMessagesCompanion.insert(
              id: 'assistant-$i',
              role: 'assistant',
              content: 'Answer $i',
              provider: const Value('knowledge_base'),
              createdAt: base.add(Duration(minutes: i * 2 + 1)),
            ),
          );
    }
    await repo.sendMessage('Latest question?', online: true, lowData: false);
    final history = (bodies.single['history'] as List).cast<Map<String, dynamic>>();
    expect(history, hasLength(6));
    // Four rounds = eight messages; the newest six are rounds 1, 2 and 3.
    expect(history.map((m) => m['content']).toList(), [
      'Question 1',
      'Answer 1',
      'Question 2',
      'Answer 2',
      'Question 3',
      'Answer 3',
    ]);
    api.dispose();
  });

  test('a retryable network failure keeps the question queued for sync', () async {
    final api = apiWith((request) async => jsonResponse({'detail': 'Service busy'}, 503));
    final repo = AssistantRepository(db, api);
    final outcome = await repo.sendMessage('Watering schedule?', online: true, lowData: false);
    expect(outcome, AssistantSendOutcome.queued);
    final messages = await repo.getMessages();
    expect(messages, hasLength(1));
    expect(messages.single.provider, 'queued');
    expect(await repo.queuedMessages(), hasLength(1));
    api.dispose();
  });

  test('an http.ClientException is treated as retryable and queues the question', () async {
    final api = apiWith((request) async => throw http.ClientException('connection reset'));
    final repo = AssistantRepository(db, api);
    final outcome = await repo.sendMessage('Offline mid-send?', online: true, lowData: false);
    expect(outcome, AssistantSendOutcome.queued);
    expect((await repo.getMessages()).single.provider, 'queued');
    api.dispose();
  });

  test('a permanent rejection is rethrown and removes the unsaved question', () async {
    final api = apiWith((request) async => jsonResponse({'detail': 'Message is not allowed'}, 422));
    final repo = AssistantRepository(db, api);
    await expectLater(
      repo.sendMessage('Bad question', online: true, lowData: false),
      throwsA(isA<ApiException>()
          .having((e) => e.message, 'message', 'Message is not allowed')
          .having((e) => e.retryable, 'retryable', isFalse)),
    );
    expect(await repo.getMessages(), isEmpty);
    api.dispose();
  });

  test('an empty answer from the server is retryable and stays queued', () async {
    final api = apiWith((request) async => jsonResponse(answerBody(answer: '   ')));
    final repo = AssistantRepository(db, api);
    final outcome = await repo.sendMessage('Question', online: true, lowData: false);
    expect(outcome, AssistantSendOutcome.queued);
    expect((await repo.getMessages()).single.provider, 'queued');
    api.dispose();
  });

  test('flushQueued sends queued questions in order and stops at the first network failure', () async {
    var mode = 'ok';
    final api = apiWith((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      bodies.add(body);
      if (mode == 'fail-second' && body['message'] == 'Question 2') {
        return jsonResponse({'detail': 'Busy'}, 503);
      }
      return jsonResponse(answerBody(answer: 'Reply to ${body['message']}'));
    });
    final repo = AssistantRepository(db, api);
    await repo.sendMessage('Question 1', online: false, lowData: false);
    await repo.sendMessage('Question 2', online: false, lowData: false);
    await repo.sendMessage('Question 3', online: false, lowData: false);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(await repo.queuedMessages(), hasLength(3));

    mode = 'fail-second';
    final sent = await repo.flushQueued(lowData: false, farmContext: 'Farm: Riverside');
    expect(sent, 1);
    expect(bodies.map((b) => b['message']).toList(), ['Question 1', 'Question 2']);
    expect(bodies.every((b) => b['farm_context'] == 'Farm: Riverside'), isTrue);
    // Question 1 delivered (user + assistant), Questions 2 and 3 still queued.
    expect((await repo.queuedMessages()).map((m) => m.content).toList(), ['Question 2', 'Question 3']);
    final messages = await repo.getMessages();
    expect(messages.map((m) => '${m.role}:${m.content}').toList(), [
      'user:Question 1',
      'user:Question 2',
      'user:Question 3',
      'assistant:Reply to Question 1',
    ]);

    // Next flush picks up where it left off, in order.
    mode = 'ok';
    bodies.clear();
    final sentAgain = await repo.flushQueued(lowData: true, farmContext: 'Farm: Riverside');
    expect(sentAgain, 2);
    expect(bodies.map((b) => b['message']).toList(), ['Question 2', 'Question 3']);
    expect(bodies.every((b) => b.containsKey('farm_context')), isFalse, reason: 'text-first in Low Data Mode');
    expect(await repo.queuedMessages(), isEmpty);
    api.dispose();
  });

  test('flushQueued on a permanent error replaces the question with a system message and continues', () async {
    final api = apiWith((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      bodies.add(body);
      if (body['message'] == 'Rejected question') {
        return jsonResponse({'detail': 'Message is not allowed'}, 422);
      }
      return jsonResponse(answerBody(answer: 'OK'));
    });
    final repo = AssistantRepository(db, api);
    await repo.sendMessage('Rejected question', online: false, lowData: false);
    await repo.sendMessage('Fine question', online: false, lowData: false);
    await Future<void>.delayed(const Duration(milliseconds: 5));

    final sent = await repo.flushQueued(lowData: false);
    expect(sent, 1);
    final messages = await repo.getMessages();
    expect(messages.any((m) => m.role == 'user' && m.content == 'Rejected question'), isFalse);
    final system = messages.singleWhere((m) => m.provider == 'system');
    expect(system.content, 'This question could not be sent: Message is not allowed');
    expect(messages.any((m) => m.role == 'assistant' && m.content == 'OK'), isTrue);
    expect(await repo.queuedMessages(), isEmpty);
    api.dispose();
  });

  test('clearConversation removes all messages including queued ones', () async {
    final api = apiWith((request) async => jsonResponse(answerBody()));
    final repo = AssistantRepository(db, api);
    await repo.sendMessage('One', online: false, lowData: false);
    await repo.clearConversation();
    expect(await repo.getMessages(), isEmpty);
    expect(await repo.queuedMessages(), isEmpty);
    api.dispose();
  });

  test('parseSources tolerates missing or malformed JSON', () {
    expect(AssistantRepository.parseSources(null), isEmpty);
    expect(AssistantRepository.parseSources(''), isEmpty);
    expect(AssistantRepository.parseSources('not json'), isEmpty);
    expect(AssistantRepository.parseSources('{"a":1}'), isEmpty);
    expect(AssistantRepository.parseSources('[{"title":"T"}]').single['title'], 'T');
  });
}
