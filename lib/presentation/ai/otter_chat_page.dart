import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../application/providers/ai_providers.dart';
import '../../application/providers/asr_providers.dart';
import '../../application/providers/voice_providers.dart';
import '../../application/services/ai_service.dart';
import '../../application/services/otter_actions.dart';
import '../../application/services/voice_service.dart';
import '../../core/theme/app_theme.dart';

/// 「小獭」AI 对话页：数字人家庭助手（理财 · 习惯 · 饮食）
class OtterChatPage extends ConsumerStatefulWidget {
  const OtterChatPage({super.key});

  @override
  ConsumerState<OtterChatPage> createState() => _OtterChatPageState();
}

class _OtterChatPageState extends ConsumerState<OtterChatPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();

  /// 语音状态：正在聆听 / 正在启动识别
  bool _listening = false;
  bool _startingVoice = false;

  /// 本次识别是否已经失败（避免异步 error 把按钮卡在「聆听中」）
  bool _sttFailed = false;

  /// 当前是否走火山引擎云端识别（用于停止时分派）
  bool _cloudListening = false;

  late final VoiceService _voice;

  @override
  void initState() {
    super.initState();
    _voice = ref.read(voiceServiceProvider);
  }

  @override
  void dispose() {
    if (_cloudListening) ref.read(volcAsrServiceProvider).stop();
    _voice.cancelListening();
    _voice.stopSpeaking();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final prompt = ref.read(otterSystemPromptProvider).valueOrNull;
    if (prompt == null) return;
    _input.clear();
    _focus.unfocus();

    await _voice.stopSpeaking();
    if (_listening) {
      if (_cloudListening) {
        await ref.read(volcAsrServiceProvider).stop();
      } else {
        await _voice.stopListening();
      }
      if (mounted) setState(() => _listening = false);
    }

    await ref.read(chatProvider.notifier).send(text, prompt);
    if (!mounted) return;

    // 自动朗读最新回复（仅正文，错误提示不朗读）
    if (!ref.read(voiceTtsEnabledProvider)) return;
    final msgs = ref.read(chatProvider).messages;
    if (msgs.isEmpty) return;
    final last = msgs.last;
    if (last.role != 'assistant' || last.content.startsWith('⚠️')) return;
    await _voice.speak(last.content);
  }

  /// 语音输入：点一下开始，再说一次即结束。
  /// 优先走火山引擎云端识别（配置且可用），否则回退系统语音识别。
  Future<void> _toggleListen() async {
    if (_startingVoice) return;
    if (_listening) {
      if (_cloudListening) {
        await ref.read(volcAsrServiceProvider).stop();
      } else {
        await _voice.stopListening();
      }
      if (mounted) setState(() => _listening = false);
      return;
    }

    await _voice.stopSpeaking();
    _sttFailed = false;

    // 主动申请权限：无论云端还是系统识别，录音都需要麦克风权限。
    setState(() => _startingVoice = true);
    final perm = await _voice.requestMicPermission();
    if (!mounted) return;

    if (perm == MicPermissionState.requestTimeout) {
      setState(() => _startingVoice = false);
      _showPermissionDialog(
        title: '麦克风权限没有响应',
        message: '厂商系统没有弹出授权窗口或迟迟没有返回结果（荣耀/华为部分机型会出现）。'
            '请到「设置 → 应用 → 水獭管家 → 权限 → 麦克风」手动开启，'
            '然后回来重试；也可以直接用键盘打字。',
        openSettings: true,
      );
      return;
    }
    if (perm == MicPermissionState.permanentlyDenied) {
      setState(() => _startingVoice = false);
      _showPermissionDialog(
        title: '需要麦克风权限',
        message: '你之前拒绝了录音权限且选了「不再询问」，小獭听不到你说话。'
            '请到系统设置里打开「水獭管家」的麦克风权限，再回来试试～',
        openSettings: true,
      );
      return;
    }
    if (perm == MicPermissionState.denied) {
      setState(() => _startingVoice = false);
      _showPermissionDialog(
        title: '需要麦克风权限',
        message: '语音输入需要录音权限。请在接下来的系统弹窗里点「允许」，小獭才能听到你说话～',
        openSettings: false,
      );
      return;
    }

    final asrConfig = ref.read(asrConfigProvider);
    if (asrConfig.usable) {
      await _startCloudAsr(asrConfig.apiKey);
    } else {
      await _startSystemStt();
    }
  }

  /// 火山引擎云端流式识别
  Future<void> _startCloudAsr(String apiKey) async {
    final asr = ref.read(volcAsrServiceProvider);
    final ok = await asr.start(
      apiKey: apiKey,
      onResult: (r) {
        if (!mounted) return;
        if (!r.ok) {
          _sttFailed = true;
          setState(() => _listening = false);
          _toast(r.error ?? '语音识别失败');
          return;
        }
        if (r.text.isEmpty) return;
        _input.value = TextEditingValue(
          text: r.text,
          selection: TextSelection.collapsed(offset: r.text.length),
        );
        if (r.isFinal) {
          setState(() => _listening = false);
          _send();
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _startingVoice = false;
      _cloudListening = ok;
      _listening = ok && !_sttFailed;
    });
  }

  /// 系统语音识别（兜底）
  Future<void> _startSystemStt() async {
    final ok = await _voice.startListening(
      onResult: (text, isFinal) {
        if (!mounted || text.isEmpty) return;
        _input.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
        if (isFinal) {
          setState(() => _listening = false);
          _send();
        }
      },
      onStatus: (listening) {
        if (!mounted) return;
        if (_listening != listening) setState(() => _listening = listening);
      },
      onError: (msg) {
        if (!mounted) return;
        _sttFailed = true;
        setState(() => _listening = false);
        if (msg.contains('语音服务连接失败') ||
            msg.contains('没有可用的语音识别服务') ||
            msg.contains('响应超时') ||
            msg.contains('启动超时')) {
          _showSttServiceDialog(msg);
        } else {
          _toast(msg);
        }
      },
    );

    if (!mounted) return;
    setState(() {
      _startingVoice = false;
      _cloudListening = false;
      _listening = ok && !_sttFailed;
    });
  }

  /// 语音服务不可用时的引导：给出可操作的解决路径，而不是一闪而过的提示。
  void _showSttServiceDialog(String detail) {
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('语音识别暂时用不了'),
        content: Text(
          '$detail\n\n'
          '小獭的语音输入走的是手机自带的语音识别服务。国内设备常见原因是'
          '系统默认服务连不上。你可以：\n'
          '1. 确认手机已联网；\n'
          '2. 点「语音设置」，安装并启用支持中文的语音输入法'
          '（讯飞、百度、搜狗或厂商自带语音）；\n'
          '3. 在「设置 → 云端语音识别」配置火山引擎 Key，绕开系统服务；\n'
          '4. 或直接用键盘打字，小獭一样能听懂～',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('用键盘输入'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('语音设置'),
          ),
        ],
      ),
    ).then((go) async {
      if (go != true) return;
      final ok = await _voice.openVoiceInputSettings();
      if (!ok && mounted) {
        _toast('没能打开系统设置，请到「设置 → 系统 → 语音输入」里手动开启');
      }
    });
  }

  /// 权限引导对话框：[openSettings] 为真时提供「去设置」按钮
  void _showPermissionDialog({
    required String title,
    required String message,
    required bool openSettings,
  }) {
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('知道了'),
          ),
          if (openSettings)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('去设置'),
            ),
        ],
      ),
    ).then((go) async {
      if (go == true) await _voice.openAppSettings();
    });
  }

  Future<void> _speak(AiMessage m) async {
    final ok = await _voice.speak(m.content);
    if (!ok) _toast('这台设备暂不可用语音播报');
  }

  /// 切换 / 新建 / 删除会话后，只重置输入等页面临时状态；
  /// 指令执行状态由全局 Provider 按会话保存，不能在这里清空。
  void _resetForSessionChange() {
    _input.clear();
    _focus.unfocus();
    _voice.stopSpeaking();
  }

  void _showSessions() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _SessionSheet(onChanged: _resetForSessionChange),
    );
  }

  /// 执行一条指令
  Future<void> _runAction(String key, OtterAction a) async {
    try {
      final msg = await ref.read(otterActionExecutorProvider)(a);
      if (!mounted) return;
      ref.read(otterActionStateProvider.notifier).markDone(key);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text('执行失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = ref.watch(aiConfigProvider);
    final chat = ref.watch(chatProvider);
    final actionState = ref.watch(otterActionStateProvider);
    final ttsOn = ref.watch(voiceTtsEnabledProvider);
    // 监听音色：provider 未创建时 voiceService 里的音色不会被下发，朗读仍是系统默认声
    ref.watch(voiceStyleProvider);
    // 必须监听财务快照，autoDispose provider 才会真正加载
    final promptReady = ref.watch(otterSystemPromptProvider).hasValue;
    final scheme = Theme.of(context).colorScheme;

    if (!config.isConfigured) return _NotConfiguredView(config: config);

    final messages = chat.messages;

    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          const _OtterAvatar(size: 30),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('小獭'),
              Text(
                '${config.provider.name} · ${config.model}',
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ]),
        actions: [
          IconButton(
            tooltip: ttsOn ? '关闭语音播报' : '开启语音播报',
            icon: Icon(
              ttsOn ? Icons.volume_up_rounded : Icons.volume_off_rounded,
              color: ttsOn ? scheme.primary : scheme.onSurfaceVariant,
            ),
            onPressed: () {
              ref.read(voiceTtsEnabledProvider.notifier).toggle();
              if (ttsOn) _voice.stopSpeaking();
            },
          ),
          IconButton(
            tooltip: '新建对话',
            icon: const Icon(Icons.add_comment_rounded),
            onPressed: chat.sending
                ? null
                : () async {
                    await ref.read(chatProvider.notifier).newSession();
                    _resetForSessionChange();
                    _toast('已新建对话');
                  },
          ),
          IconButton(
            tooltip: '对话列表',
            icon: const Icon(Icons.forum_outlined),
            onPressed: chat.sending ? null : _showSessions,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: messages.isEmpty && !chat.sending
                ? _WelcomeView(onPick: (t) {
                    _input.text = t;
                    _send();
                  })
                // reverse 列表：新消息自动锚定在底部
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    itemCount: messages.length + (chat.sending ? 1 : 0),
                    itemBuilder: (context, i) {
                      final idx = messages.length - 1 - i;
                      if (idx < 0) return const _TypingBubble();
                      final m = messages[idx];
                      final isUser = m.role == 'user';
                      // AI 回复：解析指令块，正文之外渲染确认卡片
                      final actions =
                          isUser ? const <OtterAction>[] : OtterAction.parse(m.content);
                      final body = isUser
                          ? m.content
                          : (OtterAction.stripBlocks(m.content).isEmpty
                              ? '好的，主人～确认一下下面的操作：'
                              : OtterAction.stripBlocks(m.content));
                      String actionKey(int actionIndex) =>
                          '${chat.activeId}:${m.at}:$actionIndex';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _Bubble(
                            message: AiMessage(
                                role: m.role, content: body, at: m.at),
                            onSpeak: isUser ? null : () => _speak(m),
                          ),
                          if (!isUser)
                            for (var k = 0; k < actions.length; k++)
                              _ActionCard(
                                action: actions[k],
                                done: actionState.isDone(actionKey(k)),
                                ignored: actionState.isIgnored(actionKey(k)),
                                onRun: () => _runAction(actionKey(k), actions[k]),
                                onIgnore: () => ref
                                    .read(otterActionStateProvider.notifier)
                                    .markIgnored(actionKey(k)),
                              ),
                        ],
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      enabled: !chat.sending,
                      decoration: InputDecoration(
                        hintText: _listening
                            ? '正在聆听…说完自动发送'
                            : chat.sending
                                ? '小獭思考中…'
                                : '可以打字，也可以点麦克风说话～',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: _listening
                              ? BorderSide(color: scheme.error, width: 1.4)
                              : BorderSide.none,
                        ),
                        filled: true,
                        fillColor: Theme.of(context).colorScheme.surface,
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: _listening ? '停止聆听' : '语音输入',
                    onPressed:
                        (chat.sending || !promptReady) ? null : _toggleListen,
                    icon: _startingVoice
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            _listening
                                ? Icons.stop_circle_rounded
                                : Icons.mic_none_rounded,
                            size: 22,
                            color: _listening ? scheme.error : null,
                          ),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    onPressed: (chat.sending || !promptReady) ? null : _send,
                    icon: chat.sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded, size: 20),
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

// ---------------------------------------------------------------------------
// 对话列表：新建 / 切换 / 删除 / 清空
// ---------------------------------------------------------------------------

/// 相对时间标签（今天 / 昨天 / M/D）
String _relativeTime(int at, DateTime now) {
  final d = DateTime.fromMillisecondsSinceEpoch(at);
  final hm =
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  if (d.year == now.year && d.month == now.month && d.day == now.day) {
    return '今天 $hm';
  }
  final y = now.subtract(const Duration(days: 1));
  if (d.year == y.year && d.month == y.month && d.day == y.day) return '昨天';
  return '${d.month}/${d.day}';
}

class _SessionSheet extends ConsumerWidget {
  const _SessionSheet({required this.onChanged});

  /// 会话发生变化后通知页面重置输入与指令状态
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chat = ref.watch(chatProvider);
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final notifier = ref.read(chatProvider.notifier);

    Future<void> confirmDelete(BuildContext ctx, ChatSession s) async {
      final ok = await showDialog<bool>(
        context: ctx,
        builder: (dctx) => AlertDialog(
          title: const Text('删除对话'),
          content: Text('确定要删除「${s.title}」吗？删除后无法恢复。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('取消')),
            FilledButton(
                style: FilledButton.styleFrom(backgroundColor: scheme.error),
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('删除')),
          ],
        ),
      );
      if (ok != true) return;
      await notifier.deleteSession(s.id);
      onChanged();
    }

    Future<void> confirmClear(BuildContext ctx) async {
      final ok = await showDialog<bool>(
        context: ctx,
        builder: (dctx) => AlertDialog(
          title: const Text('清空当前对话'),
          content: const Text('确定清空当前对话的全部消息吗？会话本身会保留。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(dctx, true),
                child: const Text('清空')),
          ],
        ),
      );
      if (ok != true) return;
      await notifier.clear();
      onChanged();
      if (ctx.mounted) Navigator.pop(ctx);
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 16, 8),
              child: Row(
                children: [
                  Text('对话列表',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const Spacer(),
                  Text('${chat.sessions.length} 个',
                      style: Theme.of(context)
                          .textTheme
                          .labelLarge
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
            Flexible(
              child: chat.sessions.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(32),
                      child: Text('还没有对话，点下面「新建对话」开始吧'),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      itemCount: chat.sessions.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 2),
                      itemBuilder: (ctx, i) {
                        final s = chat.sessions[i];
                        final active = s.id == chat.activeId;
                        return Container(
                          decoration: BoxDecoration(
                            color: active
                                ? scheme.primaryContainer.withValues(alpha: 0.45)
                                : null,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: ListTile(
                            leading: Icon(
                              active
                                  ? Icons.forum_rounded
                                  : Icons.forum_outlined,
                              color: active
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    s.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: active
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                      color: active
                                          ? scheme.primary
                                          : scheme.onSurface,
                                    ),
                                  ),
                                ),
                                if (active)
                                  Padding(
                                    padding: const EdgeInsets.only(left: 6),
                                    child: Text(
                                      '当前',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(color: scheme.primary),
                                    ),
                                  ),
                              ],
                            ),
                            subtitle: Text(
                              '${sessionPreview(s.messages)} · ${_relativeTime(s.updatedAt, now)} · ${s.messages.length} 条',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: IconButton(
                              tooltip: '删除对话',
                              icon: Icon(Icons.delete_outline_rounded,
                                  size: 20,
                                  color: scheme.onSurfaceVariant),
                              onPressed: () => confirmDelete(ctx, s),
                            ),
                            onTap: () async {
                              await notifier.switchSession(s.id);
                              onChanged();
                              if (ctx.mounted) Navigator.pop(ctx);
                            },
                          ),
                        );
                      },
                    ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: Icon(Icons.add_comment_rounded, color: scheme.primary),
              title: const Text('新建对话'),
              onTap: () async {
                await notifier.newSession();
                onChanged();
                if (context.mounted) Navigator.pop(context);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_sweep_outlined,
                  color: scheme.onSurfaceVariant),
              title: const Text('清空当前对话'),
              subtitle: const Text('保留会话，只清空消息'),
              onTap: () => confirmClear(context),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 未配置引导
// ---------------------------------------------------------------------------

class _NotConfiguredView extends StatelessWidget {
  const _NotConfiguredView({required this.config});

  final AiConfig config;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Row(children: [
        _OtterAvatar(size: 30),
        SizedBox(width: 8),
        Text('小獭'),
      ])),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const _OtterAvatar(size: 96),
              const SizedBox(height: 20),
              Text('小獭还在睡觉…',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(
                '先到「我的 → AI 助手」里选个服务商（DeepSeek / 通义千问 / 智谱 / Kimi / OpenAI），'
                '填入对应的 API Key，叫醒小獭后它就能帮你管账、看理财、养成好习惯啦。',
                textAlign: TextAlign.center,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                icon: const Icon(Icons.settings_rounded, size: 18),
                label: const Text('去配置 AI'),
                onPressed: () => context.go('/settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 欢迎语与快捷问题
// ---------------------------------------------------------------------------

class _WelcomeView extends StatelessWidget {
  const _WelcomeView({required this.onPick});

  final ValueChanged<String> onPick;

  static const _suggestions = [
    '这个月我花得怎么样？',
    '帮我分析一下理财盈亏',
    '帮我建一个每天喝 8 杯水的习惯',
    '记一笔：今天午饭花了 25 元',
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const SizedBox(height: 16),
          const _OtterAvatar(size: 88),
          const SizedBox(height: 16),
          Text('主人好呀，我是小獭 🦦',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(
            '管账、看理财、养成好习惯，都可以找我～\n可以打字，也可以点麦克风直接说话。',
            textAlign: TextAlign.center,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 24),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              for (final s in _suggestions)
                _SuggestionChip(label: s, onTap: () => onPick(s)),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 气泡
// ---------------------------------------------------------------------------

/// 欢迎页快捷问题按钮：白底 + 品牌橘描边 + 深色粗体，保证可读性。
class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: AppColors.seed.withValues(alpha: 0.45)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _OtterAvatar extends StatelessWidget {
  const _OtterAvatar({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: Image.asset(
        'assets/habit_icons/otter_face.png',
        width: size,
        height: size,
        fit: BoxFit.cover,
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, this.onSpeak});

  final AiMessage message;

  /// 非空时在气泡右下角显示「朗读」按钮
  final VoidCallback? onSpeak;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final scheme = Theme.of(context).colorScheme;
    final isError = message.content.startsWith('⚠️');

    final bubbleColor = isUser
        ? scheme.primary
        : isError
            ? scheme.errorContainer
            : scheme.surfaceContainerHighest;
    final textColor = isUser
        ? scheme.onPrimary
        : isError
            ? scheme.onErrorContainer
            : scheme.onSurface;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisAlignment:
              isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
          children: [
            if (!isUser) ...[
              const _OtterAvatar(size: 28),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Container(
                margin: EdgeInsets.only(
                    left: isUser ? 48 : 0, right: isUser ? 0 : 48),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.72),
                decoration: BoxDecoration(
                  color: bubbleColor,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(16),
                    topRight: const Radius.circular(16),
                    bottomLeft: Radius.circular(isUser ? 16 : 4),
                    bottomRight: Radius.circular(isUser ? 4 : 16),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectableText(
                      message.content,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: textColor, height: 1.4),
                    ),
                    if (onSpeak != null)
                      Align(
                        alignment: Alignment.centerRight,
                        child: InkWell(
                          onTap: onSpeak,
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2, left: 8),
                            child: Icon(
                              Icons.volume_up_rounded,
                              size: 16,
                              color: textColor.withValues(alpha: 0.55),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 指令确认卡片：小獭想做的事，主人点「执行」才生效
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.action,
    required this.done,
    required this.ignored,
    required this.onRun,
    required this.onIgnore,
  });

  final OtterAction action;
  final bool done;
  final bool ignored;
  final VoidCallback onRun;
  final VoidCallback onIgnore;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, accent) = switch (action.type) {
      OtterActionType.createHabit => (Icons.add_task_rounded, Colors.teal),
      OtterActionType.addExpense => (Icons.payments_rounded, Colors.orange),
      OtterActionType.addInvest => (Icons.trending_up_rounded, Colors.indigo),
    };

    return Padding(
      padding: const EdgeInsets.only(left: 34, bottom: 6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: done ? scheme.primary : accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                done ? '${action.summary}（已执行）' : action.summary,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.3,
                  color: done || ignored
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface,
                  decoration: ignored ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
            if (!done && !ignored) ...[
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: onIgnore,
                child: const Text('忽略'),
              ),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: onRun,
                child: const Text('执行'),
              ),
            ] else
              Icon(
                done ? Icons.check_circle_rounded : Icons.block_rounded,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const _OtterAvatar(size: 28),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                  bottomLeft: Radius.circular(4),
                  bottomRight: Radius.circular(16),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: List.generate(3, (i) {
                  return Container(
                    width: 7,
                    height: 7,
                    margin: EdgeInsets.only(right: i == 2 ? 0 : 5),
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                      shape: BoxShape.circle,
                    ),
                  );
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
