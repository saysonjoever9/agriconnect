import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/policies/low_data_policy.dart';
import '../../core/utils/time_utils.dart';
import '../local/app_database.dart';

enum AssistantSendOutcome { answered, queued }

class AssistantRepository {
  AssistantRepository(this.db, this.api);

  final AppDatabase db;
  final ApiClient api;

  static const queuedProvider = 'queued';

  Stream<List<ChatMessageRow>> watchMessages({int limit = 200}) {
    return (db.select(db.chatMessages)
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
          ..limit(limit))
        .watch();
  }

  Future<List<ChatMessageRow>> getMessages() {
    return (db.select(db.chatMessages)..orderBy([(t) => OrderingTerm.asc(t.createdAt)])).get();
  }

  Future<List<ChatMessageRow>> queuedMessages() {
    return (db.select(db.chatMessages)
          ..where((t) => t.role.equals('user') & t.provider.equals(queuedProvider))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)]))
        .get();
  }

  /// Saves the farmer's message locally first. When offline (or when a
  /// retryable network error occurs) the message stays in the queue and is
  /// sent automatically on a later sync.
  Future<AssistantSendOutcome> sendMessage(
    String text, {
    required bool online,
    required bool lowData,
    String? farmContext,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return AssistantSendOutcome.queued;
    final id = const Uuid().v4();
    final now = nowUtc();
    await db.into(db.chatMessages).insert(
          ChatMessagesCompanion.insert(
            id: id,
            role: 'user',
            content: trimmed,
            provider: Value(online ? null : queuedProvider),
            createdAt: now,
          ),
        );
    if (!online) return AssistantSendOutcome.queued;
    try {
      final delivered = await _deliver(id, lowData: lowData, farmContext: farmContext);
      return delivered ? AssistantSendOutcome.answered : AssistantSendOutcome.queued;
    } on ApiException catch (e) {
      if (e.retryable) {
        await _markQueued(id);
        return AssistantSendOutcome.queued;
      }
      // The question was rejected outright. Remove it so the local history
      // matches what the screen tells the farmer ("It was not saved").
      await (db.delete(db.chatMessages)..where((t) => t.id.equals(id))).go();
      rethrow;
    } catch (_) {
      await (db.delete(db.chatMessages)..where((t) => t.id.equals(id))).go();
      rethrow;
    }
  }

  Future<void> _markQueued(String id) async {
    await (db.update(db.chatMessages)..where((t) => t.id.equals(id))).write(
      const ChatMessagesCompanion(provider: Value(queuedProvider)),
    );
  }

  Future<bool> _deliver(String messageId, {required bool lowData, String? farmContext}) async {
    final message = await (db.select(db.chatMessages)..where((t) => t.id.equals(messageId))).getSingleOrNull();
    if (message == null) return false;
    final history = <Map<String, String>>[];
    if (LowDataPolicy.includeAssistantHistory(lowData)) {
      final previous = await (db.select(db.chatMessages)
            ..where((t) =>
                t.createdAt.isSmallerThanValue(message.createdAt) &
                t.provider.isNotValue(queuedProvider))
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
            ..limit(LowDataPolicy.assistantHistoryLimit(lowData)))
          .get();
      final ordered = previous.reversed.where((m) => m.role == 'user' || m.role == 'assistant').toList();
      for (final item in ordered) {
        history.add({'role': item.role, 'content': item.content});
      }
    }
    final payload = <String, dynamic>{
      'message': message.content,
      'history': history,
    };
    if (!lowData && farmContext != null && farmContext.trim().isNotEmpty) {
      payload['farm_context'] = farmContext.trim();
    }
    final response = await api.postJson(
      '/assistant/chat',
      body: payload,
      timeout: const Duration(seconds: 45),
    ) as Map<String, dynamic>;
    final answer = (response['answer'] as String? ?? '').trim();
    if (answer.isEmpty) {
      throw ApiException('The assistant returned an empty reply.', retryable: true);
    }
    final now = nowUtc();
    await db.transaction(() async {
      await (db.update(db.chatMessages)..where((t) => t.id.equals(message.id))).write(
        const ChatMessagesCompanion(provider: Value(null)),
      );
      await db.into(db.chatMessages).insert(
            ChatMessagesCompanion.insert(
              id: const Uuid().v4(),
              role: 'assistant',
              content: answer,
              provider: Value(response['provider'] as String? ?? 'knowledge_base'),
              sourcesJson: Value(response['sources'] == null ? null : jsonEncode(response['sources'])),
              createdAt: now.isAfter(message.createdAt) ? now : message.createdAt.add(const Duration(microseconds: 1)),
            ),
          );
    });
    return true;
  }

  /// Sends queued messages in order. Stops at the first network failure so
  /// order is preserved and the rest stay queued.
  Future<int> flushQueued({required bool lowData, String? farmContext}) async {
    final queued = await queuedMessages();
    var sent = 0;
    for (final message in queued) {
      try {
        final ok = await _deliver(message.id, lowData: lowData, farmContext: farmContext);
        if (!ok) break;
        sent++;
      } on ApiException catch (e) {
        if (!e.retryable) {
          await (db.delete(db.chatMessages)..where((t) => t.id.equals(message.id))).go();
          await db.into(db.chatMessages).insert(
                ChatMessagesCompanion.insert(
                  id: const Uuid().v4(),
                  role: 'assistant',
                  content: 'This question could not be sent: ${e.message}',
                  provider: const Value('system'),
                  createdAt: nowUtc(),
                ),
              );
          continue;
        }
        break;
      }
    }
    return sent;
  }

  Future<void> clearConversation() async {
    await db.delete(db.chatMessages).go();
  }

  static List<Map<String, dynamic>> parseSources(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List<dynamic>).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }
}
