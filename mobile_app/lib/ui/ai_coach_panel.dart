// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../integrations/ai_coach_service.dart';
import '../storage/app_database.dart';
import 'widgets/premium_components.dart';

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

  void _useQuickPrompt(String prompt) {
    HapticFeedback.lightImpact();
    _question.text = prompt;
    if (_keyConfigured && _consentToSendHealthSummary) {
      _send();
    } else {
      setState(() {
        _status = 'Configure a provider key and consent before sending.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('AI Coach',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        )),
                const SizedBox(height: 3),
                const Text(
                  'A 14-day health summary is shared only after consent and when you send a question.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (_turns.isEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      ActionChip(
                        label: const Text('How should I train today?'),
                        onPressed: () =>
                            _useQuickPrompt('How should I train today?'),
                      ),
                      ActionChip(
                        label: const Text('Why is my HRV low?'),
                        onPressed: () => _useQuickPrompt('Why is my HRV low?'),
                      ),
                    ],
                  ),
                ],
                Theme(
                  data: Theme.of(context).copyWith(
                    dividerColor: Colors.transparent,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    title: Text(
                      'Provider & privacy settings',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    children: [
                      DropdownButtonFormField<AiCoachProvider>(
                        initialValue: _provider,
                        decoration:
                            const InputDecoration(labelText: 'AI provider'),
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
                      const SizedBox(height: 8),
                      TextField(
                        controller: _key,
                        obscureText: true,
                        autocorrect: false,
                        decoration: InputDecoration(
                          labelText: '${_provider.label} API key',
                          helperText: _keyConfigured
                              ? 'A key is configured; it is never displayed.'
                              : 'Use your own key; provider usage may incur charges.',
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: HapticActionButton(
                              label: 'Save key securely',
                              icon: Icons.key,
                              onPressed: _working ? null : _saveKey,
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
                        title:
                            const Text('Send my health summary with questions'),
                        subtitle: const Text(
                          'The selected provider receives your summary and chat over HTTPS.',
                        ),
                        value: _consentToSendHealthSummary,
                        onChanged: (value) => setState(
                          () => _consentToSendHealthSummary = value ?? false,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _turns.isEmpty
                ? const Center(
                    child: Text('Your chat will appear here.'),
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
