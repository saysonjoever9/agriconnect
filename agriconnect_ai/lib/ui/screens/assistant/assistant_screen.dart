import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../providers.dart';
import '../../sync_actions.dart';

class AssistantScreen extends ConsumerStatefulWidget {
  const AssistantScreen({super.key});

  @override
  ConsumerState<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends ConsumerState<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _sending = false;
  String? _inputError;

  static const _suggestions = [
    'How do I do safe alternate wetting and drying for rice?',
    'What should I check first for tomato leaf diseases?',
    'How can I tell early blight from Septoria leaf spot?',
  ];

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final error = validateAssistantMessage(_input.text);
    if (error != null) {
      setState(() => _inputError = error);
      return;
    }
    final text = _input.text.trim();
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _inputError = null;
    });
    final sync = ref.read(syncControllerProvider);
    final lowData = ref.read(lowDataModeProvider);
    final repo = ref.read(assistantRepositoryProvider);
    try {
      String? farmContext;
      if (sync.isOnline && !lowData) {
        farmContext = await buildFarmContext(ref.read(farmRepositoryProvider));
      }
      final outcome = await repo.sendMessage(
        text,
        online: sync.isOnline,
        lowData: lowData,
        farmContext: farmContext,
      );
      if (!mounted) return;
      _input.clear();
      if (outcome == AssistantSendOutcome.queued) {
        showAppSnack(context, 'Question saved. It will be sent automatically when you are online.');
      }
    } on ApiException catch (e) {
      if (mounted) showAppSnack(context, e.message, error: true);
    } catch (_) {
      if (mounted) {
        showAppSnack(context, 'The question could not be sent. It was not saved — please try again.', error: true);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _clear() async {
    final ok = await confirmDialog(
      context,
      title: 'Clear conversation?',
      message: 'All assistant messages on this device will be removed. Queued questions that were not sent yet will also be removed.',
      confirmLabel: 'Clear',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(assistantRepositoryProvider).clearConversation();
    if (mounted) showAppSnack(context, 'Conversation cleared.');
  }

  void _useSuggestion(String text) {
    setState(() {
      _input.text = text;
      _inputError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final messages = ref.watch(chatMessagesProvider).valueOrNull ?? const <ChatMessageRow>[];
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Farm assistant',
        actions: [
          IconButton(
            tooltip: 'Clear conversation',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: messages.isEmpty && !_sending ? null : _clear,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!sync.isOnline) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: InlineNotice(
                tone: NoticeTone.warning,
                title: sync.snapshotIsBackendDown ? 'Assistant service unreachable' : 'You are offline',
                message: 'New answers need internet. You can still write a question now — it is saved on this device and answered during sync.',
              ),
            ),
          ] else if (lowData) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: InlineNotice(
                tone: NoticeTone.info,
                title: 'Low Data Mode',
                message: 'Assistant requests are sent as text only, without chat history or farm context, to keep data use small.',
              ),
            ),
          ],
          Expanded(
            child: messages.isEmpty && !_sending
                ? _AssistantIntro(suggestions: _suggestions, onSuggestion: _useSuggestion)
                : ListView.builder(
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
                    itemCount: messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == 0) {
                        return const _TypingBubble();
                      }
                      final offset = _sending ? 1 : 0;
                      final message = messages[messages.length - 1 - (index - offset)];
                      return _MessageBubble(message: message);
                    },
                  ),
          ),
          Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: AppColors.line)),
            ),
            padding: EdgeInsets.fromLTRB(12, 9, 12, 9 + MediaQuery.of(context).padding.bottom),
            child: SafeArea(
              top: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          minLines: 1,
                          maxLines: 4,
                          maxLength: 2000,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => _send(),
                          onChanged: (_) {
                            if (_inputError != null) setState(() => _inputError = null);
                          },
                          decoration: InputDecoration(
                            hintText: 'Ask about crops, pests, or farm tasks',
                            counterText: '',
                            errorText: _inputError,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: SizedBox(
                          width: 46,
                          height: 46,
                          child: FilledButton(
                            onPressed: _sending ? null : _send,
                            style: FilledButton.styleFrom(
                              padding: EdgeInsets.zero,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            child: _sending
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.arrow_upward, size: 21),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 4, left: 2),
                    child: Text(
                      'General guidance only. Confirm locally before using pesticides or other treatments.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AssistantIntro extends StatelessWidget {
  const _AssistantIntro({required this.suggestions, required this.onSuggestion});

  final List<String> suggestions;
  final ValueChanged<String> onSuggestion;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 24),
      children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(color: AppColors.greenTint, borderRadius: BorderRadius.circular(12)),
          child: const Icon(Icons.forum_outlined, color: AppColors.green, size: 24),
        ),
        const SizedBox(height: 12),
        const Text(
          'Ask a farming question',
          style: TextStyle(fontFamily: 'Inter', fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        const Text(
          'Get sourced answers from the AgriConnect knowledge base when you are online. If an AI model is configured on the server, '
          'it is clearly labelled; otherwise replies come from the built-in guides and disease references with citations.',
          style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
        ),
        const SizedBox(height: 18),
        const Text(
          'Try asking',
          style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        ...suggestions.map(
          (s) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AppCard(
              padding: EdgeInsets.zero,
              child: ListTile(
                title: Text(s, style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.4)),
                trailing: const Icon(Icons.north_west, size: 17, color: AppColors.muted),
                onTap: () => onSuggestion(s),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        const InlineNotice(
          tone: NoticeTone.info,
          message: 'Questions sent without internet are queued on this device and answered during your next sync. '
              'In Low Data Mode, chat history and farm details are left out of the request.',
        ),
      ],
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
        decoration: BoxDecoration(
          color: AppColors.subtleFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.line),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text(
              'Finding an answer…',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, color: AppColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});

  final ChatMessageRow message;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final isSystem = message.role == 'system';
    final isQueued = isUser && message.provider == AssistantRepository.queuedProvider;
    final sources = AssistantRepository.parseSources(message.sourcesJson);
    final provider = message.provider;

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.green,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  message.content,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, height: 1.45, color: Colors.white),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 10, right: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isQueued) ...[
                      const Icon(Icons.schedule_outlined, size: 13, color: AppColors.amber),
                      const SizedBox(width: 3),
                      const Text(
                        'Waiting to send',
                        style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.amber),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Text(
                      formatRelative(message.createdAt),
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final bg = isSystem ? AppColors.amberTint : AppColors.subtleFill;
    final border = isSystem ? AppColors.amber.withValues(alpha: 0.25) : AppColors.line;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.9),
        child: Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(13, 11, 13, 10),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isSystem) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      provider == 'openai' ? Icons.auto_awesome_outlined : Icons.menu_book_outlined,
                      size: 14,
                      color: AppColors.green,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      provider == 'openai'
                          ? 'AI model answer'
                          : provider == 'knowledge_base'
                              ? 'Knowledge base answer'
                              : 'Assistant',
                      style: const TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.greenDark,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              if (isSystem)
                Text(
                  message.content,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.45, color: AppColors.ink),
                )
              else
                MarkdownBody(
                  data: message.content,
                  selectable: true,
                  styleSheet: MarkdownStyleSheet(
                    p: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, height: 1.5, color: AppColors.ink),
                    h1: const TextStyle(fontFamily: 'Inter', fontSize: 18, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
                    h2: const TextStyle(fontFamily: 'Inter', fontSize: 16, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
                    h3: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w700, height: 1.3, color: AppColors.ink),
                    listBullet: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, height: 1.5, color: AppColors.ink),
                    strong: const TextStyle(fontFamily: 'Inter', fontWeight: FontWeight.w700, color: AppColors.ink),
                    blockquote: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45, color: AppColors.muted),
                    blockquoteDecoration: const BoxDecoration(
                      border: Border(left: BorderSide(color: AppColors.green, width: 3)),
                    ),
                    blockquotePadding: const EdgeInsets.only(left: 10),
                    code: const TextStyle(fontFamily: 'monospace', fontSize: 13, backgroundColor: Colors.white),
                  ),
                ),
              if (sources.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 8),
                const Text(
                  'Sources',
                  style: TextStyle(fontFamily: 'Inter', fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.muted),
                ),
                const SizedBox(height: 4),
                ...sources.map((source) {
                  final kind = (source['kind'] ?? '').toString();
                  final title = (source['title'] ?? 'Reference').toString();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            kind == 'disease' ? Icons.coronavirus_outlined : Icons.article_outlined,
                            size: 14,
                            color: AppColors.green,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            kind == 'disease' ? '$title (disease reference)' : '$title (guide)',
                            style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.ink),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      isSystem ? 'Not sent for review' : 'General guidance only — confirm locally.',
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 11, color: AppColors.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatRelative(message.createdAt),
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 11, color: AppColors.muted),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
