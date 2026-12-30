// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../integrations/ai_coach_service.dart';
import '../storage/app_database.dart';

class AiCoachPanel extends StatefulWidget {
  const AiCoachPanel({required this.database, super.key});

  final AppDatabase database;

  @override
  State<AiCoachPanel> createState() => _AiCoachPanelState();
}

class _AiCoachPanelState extends State<AiCoachPanel> {
  final _service = AiCoachService();
  final _key = TextEditingController();
  final _question = TextEditingController();
  final _scrollController = ScrollController();
  final _turns = <AiCoachTurn>[];
  AiCoachProvider _provider = AiCoachProvider.openAI;
  bool _keyConfigured = false;
  bool _consentToSendHealthSummary = false;
  bool _working = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _refreshKeyStatus();
  }

  @override
  void dispose() {
    _service.close();
    _key.dispose();
    _question.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _refreshKeyStatus() async {
    try {
      final configured = await _service.hasApiKey(_provider);
      if (mounted) setState(() => _keyConfigured = configured);
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Secure key storage unavailable: $error');
      }
    }
  }

  Future<void> _saveKey() async {
    try {
      await _service.saveApiKey(_provider, _key.text);
      _key.clear();
      await _refreshKeyStatus();
      if (mounted) {
        setState(() =>
            _status = '${_provider.label} key saved securely on this device.');
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not save API key: $error');
    }
  }

  Future<void> _deleteKey() async {
    try {
      await _service.deleteApiKey(_provider);
      if (mounted) {
        setState(() {
          _keyConfigured = false;
          _status = '${_provider.label} key removed from secure storage.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not remove API key: $error');
    }
  }

  Future<void> _send() async {
    final prompt = _question.text.trim();
    if (prompt.isEmpty || _working) return;
    if (!_consentToSendHealthSummary) {
      setState(
          () => _status = 'Confirm data sharing before sending a question.');
      return;
    }
    final history = List<AiCoachTurn>.unmodifiable(_turns);
    setState(() {
      _working = true;
      _status = null;
      _turns.add(AiCoachTurn(role: 'user', content: prompt));
      _question.clear();
    });
    try {
      final summary =
          await CoachSummaryBuilder(widget.database).build14DaySummary();
      final response = await _service.ask(
        provider: _provider,
        question: prompt,
        fourteenDaySummary: summary,
        conversation: history,
      );
      if (mounted) {
        setState(() => _turns.add(
              AiCoachTurn(role: 'assistant', content: response),
            ));
        _scrollToEnd();
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Coach request failed: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('AI Coach · bring your own key',
                    style: Theme.of(context).textTheme.headlineSmall),
                const Text(
                  'A compact 14-day summary of recovery, HRV, estimated RHR, sleep stages, strain, recent bloodwork, and journal habits is sent to the provider only when you submit a question. API keys stay in OS secure storage.',
                ),
                DropdownButtonFormField<AiCoachProvider>(
                  initialValue: _provider,
                  decoration: const InputDecoration(labelText: 'AI provider'),
                  items: [
                    for (final provider in AiCoachProvider.values)
                      DropdownMenuItem(
                        value: provider,
                        child: Text(provider.label),
                      ),
                  ],
                  onChanged: _working
                      ? null
                      : (provider) {
                          if (provider == null) return;
                          setState(() {
                            _provider = provider;
                            _keyConfigured = false;
                          });
                          _refreshKeyStatus();
                        },
                ),
                TextField(
                  controller: _key,
                  obscureText: true,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: '${_provider.label} API key',
                    helperText: _keyConfigured
                        ? 'A key is configured; it is never displayed.'
                        : 'Paste your own API key. Provider usage may incur charges.',
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: _working ? null : _saveKey,
                        child: const Text('Save key securely'),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Delete saved key',
                      onPressed:
                          _working || !_keyConfigured ? null : _deleteKey,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Send my health summary with questions'),
                  subtitle: const Text(
                    'Your selected AI provider receives the summary and chat text over HTTPS. Do not include identifying details.',
                  ),
                  value: _consentToSendHealthSummary,
                  onChanged: (value) => setState(
                    () => _consentToSendHealthSummary = value ?? false,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _turns.isEmpty
                ? const Center(
                    child: Text('Ask about your recent training and recovery.'),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: _turns.length,
                    itemBuilder: (context, index) {
                      final turn = _turns[index];
                      return Align(
                        alignment: turn.role == 'user'
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Card(
                          color: turn.role == 'user'
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 480),
                              child: SelectableText(turn.content),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SelectableText(_status!),
            ),
          if (_working) const LinearProgressIndicator(),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _question,
                      minLines: 1,
                      maxLines: 4,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: 'Ask a training or recovery question',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  IconButton.filled(
                    tooltip: 'Send question',
                    onPressed: _working || !_keyConfigured ? null : _send,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
}
