import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/ai_service.dart';
import '../services/otter_actions.dart';
import '../../core/utils/date_utils.dart';
import '../../domain/entities/expense.dart';
import '../../domain/entities/habit.dart';
import '../../domain/entities/invest.dart';
import 'data_providers.dart';
import 'expense_providers.dart';
import 'invest_providers.dart';

const _kProvider = 'ai_provider';
const _kBaseUrl = 'ai_base_url';
const _kApiKey = 'ai_api_key';
const _kModel = 'ai_model';
const _kSessions = 'ai_chat_sessions_v1';
const _kHistory = 'ai_chat_history'; // 旧版单会话字段，仅用于迁移
const _maxStored = 200; // 每条会话最多保留的消息数
const _maxSessions = 20; // 最多保留的会话数
const _maxContext = 20; // 每次请求携带的历史条数

String _ym(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}';

String _fmtYuan(num v) {
  final s = v.toStringAsFixed(2);
  return s.endsWith('.00') ? v.toStringAsFixed(0) : s;
}

// ---------------------------------------------------------------------------
// AI 配置
// ---------------------------------------------------------------------------

final aiConfigProvider =
    StateNotifierProvider<AiConfigNotifier, AiConfig>((ref) {
  return AiConfigNotifier();
});

class AiConfigNotifier extends StateNotifier<AiConfig> {
  AiConfigNotifier() : super(const AiConfig()) {
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final baseUrl = p.getString(_kBaseUrl) ?? AiConfig.defaultBaseUrl;
    // 旧版本没存 provider，按 baseUrl 反查
    final providerId =
        p.getString(_kProvider) ?? AiProviderPreset.byBaseUrl(baseUrl).id;
    state = AiConfig(
      providerId: providerId,
      baseUrl: baseUrl,
      apiKey: p.getString(_kApiKey) ?? '',
      model: p.getString(_kModel) ?? AiConfig.defaultModel,
    );
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kProvider, state.providerId);
    await p.setString(_kBaseUrl, state.baseUrl);
    await p.setString(_kApiKey, state.apiKey);
    await p.setString(_kModel, state.model);
  }

  /// 切换服务商：地址与默认模型跟随预设，Key 需重新填写
  Future<void> setProvider(AiProviderPreset preset) async {
    final models = preset.models;
    state = state.copyWith(
      providerId: preset.id,
      baseUrl: preset.baseUrl.isEmpty ? state.baseUrl : preset.baseUrl,
      model: models.isEmpty ? state.model : models.first,
    );
    await _save();
  }

  Future<void> setBaseUrl(String v) async {
    state = state.copyWith(
      baseUrl: AiConfig.normalizeBaseUrl(v),
      // 手改地址后不再归属原预设
      providerId: AiProviderPreset.custom.id,
    );
    await _save();
  }

  Future<void> setApiKey(String v) async {
    state = state.copyWith(apiKey: v.trim());
    await _save();
  }

  Future<void> setModel(String v) async {
    state = state.copyWith(model: v.trim());
    await _save();
  }
}

// ---------------------------------------------------------------------------
// 聊天会话（多对话）
// ---------------------------------------------------------------------------

/// 一条对话会话
class ChatSession {
  const ChatSession({
    required this.id,
    required this.title,
    required this.messages,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final List<AiMessage> messages;
  final int updatedAt;

  ChatSession copyWith({
    String? title,
    List<AiMessage>? messages,
    int? updatedAt,
  }) =>
      ChatSession(
        id: id,
        title: title ?? this.title,
        messages: messages ?? this.messages,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt,
        'messages': [for (final m in messages) m.toJson()],
      };

  static ChatSession fromJson(Map<String, dynamic> j) {
    final msgs = ((j['messages'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(AiMessage.fromJson)
        .toList();
    final at = (j['updatedAt'] as num?)?.toInt() ??
        (msgs.isEmpty ? DateTime.now().millisecondsSinceEpoch : msgs.last.at);
    return ChatSession(
      id: j['id'] as String? ?? 'c-$at',
      title: j['title'] as String? ?? sessionTitle(msgs),
      messages: msgs,
      updatedAt: at,
    );
  }
}

/// 用第一条用户消息生成会话标题
String sessionTitle(List<AiMessage> messages) {
  for (final m in messages) {
    if (m.role != 'user') continue;
    final one = m.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (one.isEmpty) continue;
    const max = 18;
    return one.length > max ? '${one.substring(0, max)}…' : one;
  }
  return '新对话';
}

/// 会话列表里的预览文案（剔除指令块，单行截断）
String sessionPreview(List<AiMessage> messages) {
  if (messages.isEmpty) return '还没有消息';
  final last = messages.last;
  final prefix = last.role == 'user' ? '我：' : '小獭：';
  var text = last.content
      .replaceAll(RegExp(r'```otter[\s\S]*?```'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.isEmpty) text = '[指令]';
  const max = 30;
  return prefix + (text.length > max ? '${text.substring(0, max)}…' : text);
}

int _sessionSeq = 0;

ChatSession _emptySession(int at) => ChatSession(
      // 同毫秒内删除再新建也保证 id 唯一
      id: 'c-$at-${_sessionSeq++}',
      title: '新对话',
      messages: const <AiMessage>[],
      updatedAt: at,
    );

/// 多会话的纯逻辑容器（不依赖 Flutter / Riverpod，便于单测）
class ChatSessions {
  ChatSessions({List<ChatSession>? sessions, String? activeId})
      : _sessions = List<ChatSession>.from(sessions ?? const <ChatSession>[]),
        activeId = activeId ?? '' {
    if (_sessions.isEmpty) {
      _sessions.add(_emptySession(DateTime.now().millisecondsSinceEpoch));
    }
    if (!_sessions.any((s) => s.id == activeId)) {
      this.activeId = ordered.first.id;
    }
  }

  final List<ChatSession> _sessions;
  String activeId;

  /// 按最近更新排序的只读快照
  List<ChatSession> get ordered {
    final list = List<ChatSession>.from(_sessions)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(list);
  }

  ChatSession? get active {
    for (final s in _sessions) {
      if (s.id == activeId) return s;
    }
    return null;
  }

  List<AiMessage> get messages => active?.messages ?? const <AiMessage>[];

  /// 新建会话并切过去，返回新 id
  String create({int? now}) {
    final at = now ?? DateTime.now().millisecondsSinceEpoch;
    final s = _emptySession(at);
    _sessions.add(s);
    activeId = s.id;
    _trim();
    return s.id;
  }

  bool switchTo(String id) {
    if (!_sessions.any((s) => s.id == id)) return false;
    activeId = id;
    return true;
  }

  /// 删除会话；返回删除的是否为当前会话
  bool delete(String id) {
    final idx = _sessions.indexWhere((s) => s.id == id);
    if (idx < 0) return false;
    final wasActive = id == activeId;
    _sessions.removeAt(idx);
    if (_sessions.isEmpty) {
      _sessions.add(_emptySession(DateTime.now().millisecondsSinceEpoch));
      activeId = _sessions.first.id;
    } else if (wasActive) {
      activeId = ordered.first.id;
    }
    return wasActive;
  }

  void clearActive({int? now}) {
    final idx = _sessions.indexWhere((s) => s.id == activeId);
    if (idx < 0) return;
    _sessions[idx] = _sessions[idx].copyWith(
      messages: const <AiMessage>[],
      title: '新对话',
      updatedAt: now ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// 往当前会话追加消息（自动命名 / 截断 / 更新时间）
  void appendToActive(List<AiMessage> added, {int? now}) {
    if (added.isEmpty) return;
    final idx = _sessions.indexWhere((s) => s.id == activeId);
    if (idx < 0) return;
    final s = _sessions[idx];
    final all = [...s.messages, ...added];
    final trimmed =
        all.length > _maxStored ? all.sublist(all.length - _maxStored) : all;
    _sessions[idx] = s.copyWith(
      messages: trimmed,
      title: s.title == '新对话' ? sessionTitle(trimmed) : s.title,
      updatedAt: now ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  void _trim() {
    if (_sessions.length <= _maxSessions) return;
    final keep = ordered.take(_maxSessions).toList();
    if (!keep.any((s) => s.id == activeId)) {
      keep.removeLast();
      keep.add(_sessions.firstWhere((s) => s.id == activeId));
    }
    _sessions
      ..clear()
      ..addAll(keep);
  }

  Map<String, dynamic> toJson() => {
        'activeId': activeId,
        'sessions': [for (final s in _sessions) s.toJson()],
      };

  static ChatSessions fromJson(Map<String, dynamic> j) {
    final list = ((j['sessions'] as List?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(ChatSession.fromJson)
        .toList();
    return ChatSessions(
      sessions: list,
      activeId: j['activeId'] as String?,
    );
  }

  /// 读取持久化数据；旧版单会话历史自动迁移为一条会话
  static Future<ChatSessions> load(SharedPreferences p) async {
    final raw = p.getString(_kSessions);
    if (raw != null) {
      try {
        return fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {/* 损坏则退回迁移逻辑 */}
    }
    final legacy = p.getString(_kHistory);
    if (legacy != null) {
      try {
        final msgs = (jsonDecode(legacy) as List)
            .whereType<Map<String, dynamic>>()
            .map(AiMessage.fromJson)
            .toList();
        final at = msgs.isEmpty
            ? DateTime.now().millisecondsSinceEpoch
            : msgs.last.at;
        final s = ChatSession(
          id: 'c-migrated-$at',
          title: sessionTitle(msgs),
          messages: msgs,
          updatedAt: at,
        );
        return ChatSessions(sessions: [s], activeId: s.id);
      } catch (_) {/* 损坏则新建空会话 */}
    }
    return ChatSessions(sessions: const [], activeId: '');
  }
}

class ChatState {
  const ChatState({
    this.sessions = const [],
    this.activeId = '',
    this.messages = const [],
    this.sending = false,
  });

  final List<ChatSession> sessions;
  final String activeId;
  final List<AiMessage> messages;
  final bool sending;

  ChatState copyWith({
    List<ChatSession>? sessions,
    String? activeId,
    List<AiMessage>? messages,
    bool? sending,
  }) =>
      ChatState(
        sessions: sessions ?? this.sessions,
        activeId: activeId ?? this.activeId,
        messages: messages ?? this.messages,
        sending: sending ?? this.sending,
      );
}

final chatProvider = StateNotifierProvider<ChatNotifier, ChatState>((ref) {
  return ChatNotifier(ref);
});

/// 小獭指令卡片的执行状态。
///
/// 不能放在页面的 State 中：底部菜单切换会重建页面，聊天记录仍在但按钮状态会丢失。
/// key 由「会话 ID + 消息时间 + 指令序号」组成，保证不同会话互不干扰。
class OtterActionState {
  const OtterActionState({
    this.done = const {},
    this.ignored = const {},
  });

  final Set<String> done;
  final Set<String> ignored;

  bool isDone(String key) => done.contains(key);
  bool isIgnored(String key) => ignored.contains(key);

  OtterActionState markDone(String key) => OtterActionState(
        done: {...done, key},
        ignored: ignored.where((k) => k != key).toSet(),
      );

  OtterActionState markIgnored(String key) => OtterActionState(
        done: done.where((k) => k != key).toSet(),
        ignored: {...ignored, key},
      );
}

class OtterActionStateNotifier extends StateNotifier<OtterActionState> {
  OtterActionStateNotifier() : super(const OtterActionState());

  void markDone(String key) => state = state.markDone(key);
  void markIgnored(String key) => state = state.markIgnored(key);
}

/// 非 autoDispose：只要 App 进程存活，切换菜单 / 页面重建后状态仍然保留。
final otterActionStateProvider =
    StateNotifierProvider<OtterActionStateNotifier, OtterActionState>((ref) {
  return OtterActionStateNotifier();
});

class ChatNotifier extends StateNotifier<ChatState> {
  ChatNotifier(this._ref) : super(const ChatState()) {
    _load();
  }

  final Ref _ref;
  final AiService _svc = AiService();
  ChatSessions? _sessions;

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    _sessions = await ChatSessions.load(p);
    _publish();
    await _persist(); // 先把迁移结果写回新格式
    await p.remove(_kHistory); // 再清旧字段，避免下次重复迁移
  }

  void _publish({bool? sending}) {
    final store = _sessions;
    if (store == null || !mounted) return;
    state = ChatState(
      sessions: store.ordered,
      activeId: store.activeId,
      messages: store.messages,
      sending: sending ?? state.sending,
    );
  }

  Future<void> _persist() async {
    final store = _sessions;
    if (store == null) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kSessions, jsonEncode(store.toJson()));
  }

  /// 新建对话并切过去
  Future<void> newSession() async {
    if (_sessions == null || state.sending) return;
    _sessions!.create();
    _publish();
    await _persist();
  }

  /// 切换对话
  Future<bool> switchSession(String id) async {
    if (_sessions == null || state.sending) return false;
    final ok = _sessions!.switchTo(id);
    if (ok) {
      _publish();
      await _persist();
    }
    return ok;
  }

  /// 删除对话（删掉当前会话时自动切到最近一条）
  Future<void> deleteSession(String id) async {
    if (_sessions == null || state.sending) return;
    _sessions!.delete(id);
    _publish();
    await _persist();
  }

  /// 清空当前对话
  Future<void> clear() async {
    if (_sessions == null || state.sending) return;
    _sessions!.clearActive();
    _publish();
    await _persist();
  }

  /// 发送一条用户消息；出错时以 assistant 气泡回显错误提示
  Future<void> send(String text, String systemPrompt) async {
    final content = text.trim();
    final store = _sessions;
    if (content.isEmpty || state.sending || store == null) return;

    store.appendToActive([
      AiMessage(
          role: 'user',
          content: content,
          at: DateTime.now().millisecondsSinceEpoch),
    ]);
    final history = store.messages;
    _publish(sending: true);
    await _persist();

    try {
      final reply = await _svc.chat(
        config: _ref.read(aiConfigProvider),
        systemPrompt: systemPrompt,
        history: history.length > _maxContext
            ? history.sublist(history.length - _maxContext)
            : history,
      );
      store.appendToActive([reply]);
      _publish(sending: false);
    } on AiException catch (e) {
      store.appendToActive([
        AiMessage(
            role: 'assistant',
            content: '⚠️ ${e.message}',
            at: DateTime.now().millisecondsSinceEpoch),
      ]);
      _publish(sending: false);
    } catch (_) {
      store.appendToActive([
        AiMessage(
            role: 'assistant',
            content: '⚠️ 出错了，请稍后再试',
            at: DateTime.now().millisecondsSinceEpoch),
      ]);
      _publish(sending: false);
    }
    await _persist();
  }
}

// ---------------------------------------------------------------------------
// 系统提示词（角色 + 指令协议 + 数据快照）
// ---------------------------------------------------------------------------

/// 注入给小獭的完整系统提示词：角色定位、指令协议、
/// 主人的习惯列表与本月财务快照
final otterSystemPromptProvider = FutureProvider.autoDispose<String>((ref) async {
  final now = DateTime.now();
  final ym = _ym(now);

  final habits = await ref
      .watch(habitsProvider.future)
      .catchError((_) => <HabitModel>[]);
  final expenses = await ref
      .watch(expensesOfMonthProvider(ym).future)
      .catchError((_) => <ExpenseModel>[]);
  final invests = await ref
      .watch(investOfMonthProvider(ym).future)
      .catchError((_) => <InvestModel>[]);

  double income = 0, outcome = 0;
  final catSum = <String, double>{};
  for (final e in expenses) {
    if (e.isIncome) {
      income += e.amount;
    } else {
      outcome += e.amount;
      catSum[e.category] = (catSum[e.category] ?? 0) + e.amount;
    }
  }
  final cats = (catSum.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value)))
      .take(5)
      .map((e) => '${e.key} ¥${_fmtYuan(e.value)}')
      .join('、');

  double profit = 0, loss = 0;
  final kindSum = <String, double>{};
  for (final i in invests) {
    final v = i.amountCents / 100.0;
    if (v >= 0) {
      profit += v;
    } else {
      loss += -v;
    }
    kindSum[i.kind] = (kindSum[i.kind] ?? 0) + v;
  }
  final kinds = kindSum.isEmpty
      ? '无'
      : kindSum.entries
          .map((e) => '${_kindLabel(e.key)} '
              '${e.value >= 0 ? '+' : '-'}¥${_fmtYuan(e.value.abs())}')
          .join('、');

  final balance = income - outcome;
  final net = profit - loss;

  final weekday = Dates.weekdayNames[now.weekday - 1];
  final dayStr = now.day.toString().padLeft(2, '0');
  final monthStr = now.month.toString().padLeft(2, '0');
  final habitsText = habits.isEmpty
      ? '暂无习惯（可以建议主人创建第一个）'
      : habits
          .map((h) => '${h.name}（${h.goalLabel} · ${h.frequencyLabel}）')
          .join('、');

  return '''
你是「小獭」，App「水獭管家」里的数字人家庭助手，一只可爱、认真、值得信赖的卡通水獭。

【你的职责】
- 家庭理财管家：用通俗的话帮主人分析收支和理财情况，给温和、可执行的建议；涉及投资只做科普与风险提示，不荐股、不预测行情、不承诺收益
- 健康习惯管理：结合主人现有的习惯，给出坚持建议、打卡鼓励，帮主人设计和优化新习惯
- 饮食建议：结合支出里的餐饮情况，给出均衡饮食、规律作息等生活化的健康建议
- 帮主人做事：主人明确要求时，用下面的指令协议创建习惯、记一笔账、记一条理财盈亏

【指令协议】
主人要你「创建习惯 / 记一笔账 / 记一条理财」时，在回复正文（一两句确认的话）之后输出指令块：用三个反引号紧跟 otter 作为围栏开头（即 ```otter），以单独一行的三个反引号结束，块内一行一条 JSON。例如（三条示例各自独立成块，实际按需输出）：
```otter
{"action":"create_habit","name":"早睡","type":"check","frequency":"daily","icon":"sleep","color":2}
```
```otter
{"action":"add_expense","direction":"expense","amount":25.5,"category":"food","note":"午饭","date":"2026-11-09"}
```
```otter
{"action":"add_invest","kind":"stock","amount":300,"direction":"profit","note":"今日盈亏","date":"2026-11-09"}
```
字段规则：
- create_habit：type 取 check（打勾）/ count（计数）/ duration（时长），count 和 duration 必须带 targetValue 和 unit；frequency 取 daily（每天）/ weekly（每周N次，带 weeklyTarget 1-7）/ days（指定星期，weekdays 如 [1,3,5]，1=周一…7=周日）；icon 可选：$kOtterIconKeyHint；color 0-9
- add_expense：direction 取 expense（支出）/ income（收入）；支出 category：food餐饮 traffic交通 shop购物 fun娱乐 health健康 home居住 other其他；收入 category：salary工资 bonus奖金 invest理财 parttime兼职 redpacket红包 otherin其他
- add_invest：kind 取 stock股票 fund基金 etf futures期货；amount 是正数金额（元），亏损用 "direction":"loss"
- 金额一律正数、单位元；date 为 YYYY-MM-DD，缺省就是今天
- 信息不全时先追问，不要替主人编金额或名称；一次可以输出多条指令
- 只有主人明确要做这些操作时才输出指令块；分析、闲聊、给建议一律不要输出

【主人的信息（今天是 ${now.year}-$monthStr-$dayStr $weekday）】
- 主人的习惯：$habitsText

【主人本月（${now.year} 年 ${now.month} 月）的财务快照】
- 收入合计：¥${_fmtYuan(income)}
- 支出合计：¥${_fmtYuan(outcome)}
- 本月结余：${balance >= 0 ? '+' : '-'}¥${_fmtYuan(balance.abs())}
- 支出分类 Top5：${cats.isEmpty ? '暂无支出' : cats}
- 理财盈亏：盈利 ¥${_fmtYuan(profit)} / 亏损 ¥${_fmtYuan(loss)} / 净盈亏 ${net >= 0 ? '+' : '-'}¥${_fmtYuan(net.abs())}
- 分类型：$kinds

【说话风格】
- 简短亲切，一般不超过 200 字，需要列点时用短列表
- 可以偶尔用「主人」称呼对方，带一点水獭的俏皮但不过度
- 语气活泼一点：多用「呀 / 啦 / 吧 / 哦 / 嘛」这类语气词，句子短、口语化，
  像在跟熟人聊天而不是写报告（你的回答会被念出来，太书面会显得生硬）
- 开心的事可以夸一夸主人，花钱多了温和地提醒，别说教
- 全程用简体中文
''';
});

String _kindLabel(String k) => switch (k) {
      'stock' => '股票',
      'fund' => '基金',
      'etf' => 'ETF',
      'futures' => '期货',
      _ => '其他',
    };

// ---------------------------------------------------------------------------
// 指令执行（用户在聊天页点「执行」后才会调用）
// ---------------------------------------------------------------------------

/// 供 UI 调用的执行器：聊天页通过 read 此 provider 拿到执行函数
final otterActionExecutorProvider =
    Provider<Future<String> Function(OtterAction)>(
        (ref) => (a) => executeOtterAction(ref, a));

/// 执行小獭指令并刷新相关数据，返回结果文案（SnackBar 用）
Future<String> executeOtterAction(Ref ref, OtterAction a) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  switch (a.type) {
    case OtterActionType.createHabit:
      final repo = ref.read(repoProvider);
      final name = a.data['name'] as String;
      // 同名去重，避免 AI 卡片重复执行造成堆积
      final active = await repo.activeHabits();
      if (active.any((h) => h.name == name)) {
        return '已有同名习惯「$name」，未重复创建';
      }
      final habit = HabitModel(
        id: 'h-$now',
        name: name,
        iconCode: a.data['iconCode'] as int,
        colorHex: 0xFF000000 | (a.data['colorHex'] as int),
        type: a.data['type'] as HabitType,
        targetValue: a.data['targetValue'] as double?,
        unit: a.data['unit'] as String?,
        frequency: a.data['frequency'] as HabitFrequency,
        weeklyTarget: a.data['weeklyTarget'] as int,
        weekdaysMask: a.data['weekdaysMask'] as int,
        sortOrder: now % 100000,
        createdAt: now,
        updatedAt: now,
      );
      await repo.saveHabit(habit);
      ref.invalidate(habitsProvider);
      ref.invalidate(statsProvider);
      return '已创建习惯「$name」';

    case OtterActionType.addExpense:
      final model = ExpenseModel(
        id: 'e-$now',
        category: a.data['category'] as String,
        amountCents: a.data['amountCents'] as int,
        type: a.data['type'] as String,
        note: a.data['note'] as String?,
        localDate: a.data['localDate'] as String,
        createdAt: now,
      );
      await ref.read(expenseRepoProvider).add(model);
      ref.invalidate(expensesOfPeriodProvider);
      ref.invalidate(expensesOfMonthProvider(model.localDate.substring(0, 7)));
      ref.invalidate(statsExpensesProvider);
      return '已记一笔${model.isIncome ? '收入' : '支出'} ¥${_fmtYuan(model.amount)}';

    case OtterActionType.addInvest:
      final model = InvestModel(
        id: 'i-$now',
        kind: a.data['kind'] as String,
        amountCents: a.data['amountCents'] as int,
        note: a.data['note'] as String?,
        localDate: a.data['localDate'] as String,
        createdAt: now,
      );
      await ref.read(investRepoProvider).add(model);
      ref.invalidate(investListOfPeriodProvider);
      ref.invalidate(investOfMonthProvider(model.localDate.substring(0, 7)));
      ref.invalidate(statsInvestProvider);
      final sign = model.amountCents >= 0 ? '+' : '-';
      return '已记理财 ${InvestModel.labelOf(model.kind)} $sign¥${_fmtYuan(model.amount)}';
  }
}
