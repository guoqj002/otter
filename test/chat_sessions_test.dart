import 'package:flutter_test/flutter_test.dart';
import 'package:fitstreak/application/providers/ai_providers.dart';
import 'package:fitstreak/application/services/ai_service.dart';

AiMessage _msg(String role, String content, int at) =>
    AiMessage(role: role, content: content, at: at);

void main() {
  group('会话标题与预览', () {
    test('标题取第一条用户消息，超长截断；无用户消息则新对话', () {
      expect(sessionTitle(const []), '新对话');
      expect(sessionTitle([_msg('assistant', '你好', 1)]), '新对话');
      expect(
          sessionTitle([_msg('user', '  每天  喝八杯水  ', 2)]), '每天 喝八杯水');
      final long = sessionTitle([
        _msg('user', '一二三四五六七八九十一二三四五六七八九', 3)
      ]);
      expect(long.length, 19); // 18 字 + 省略号
      expect(long.endsWith('…'), isTrue);
    });

    test('预览取最后一条，剔除指令块并加说话人前缀', () {
      expect(sessionPreview(const []), '还没有消息');
      expect(sessionPreview([_msg('user', '午饭花了25元', 1)]), '我：午饭花了25元');
      final s = sessionPreview([
        _msg('assistant', '好的主人～\n```otter\n{"action":"add_expense"}\n```', 2),
      ]);
      expect(s, startsWith('小獭：好的主人～'));
      expect(s, isNot(contains('```')));
      expect(sessionPreview([_msg('assistant', '```otter\n{}\n```', 3)]),
          '小獭：[指令]');
    });
  });

  group('ChatSession 序列化', () {
    test('toJson / fromJson 往返保留字段', () {
      final s = ChatSession(
        id: 'c-1',
        title: '测试',
        messages: [_msg('user', '你好', 10)],
        updatedAt: 99,
      );
      final back = ChatSession.fromJson(s.toJson());
      expect(back.id, 'c-1');
      expect(back.title, '测试');
      expect(back.updatedAt, 99);
      expect(back.messages.single.content, '你好');
    });

    test('缺省字段兜底', () {
      final s = ChatSession.fromJson(<String, dynamic>{
        'messages': [
          <String, dynamic>{'role': 'user', 'content': 'hi', 'at': 5},
        ],
      });
      expect(s.id, startsWith('c-'));
      expect(s.title, 'hi');
      expect(s.updatedAt, 5);
    });
  });

  group('ChatSessions 多会话', () {
    test('空列表自动补一个空会话', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      expect(c.ordered.length, 1);
      expect(c.active!.title, '新对话');
      expect(c.messages, isEmpty);
    });

    test('新建切换后消息独立，切回来还在', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      final firstId = c.activeId;
      c.appendToActive([_msg('user', '帮我记账', 100)], now: 101);
      expect(c.active!.title, '帮我记账');

      final secondId = c.create(now: 200);
      expect(secondId, isNot(firstId));
      expect(c.activeId, secondId);
      expect(c.messages, isEmpty);

      expect(c.switchTo(firstId), isTrue);
      expect(c.messages.single.content, '帮我记账');
      expect(c.switchTo('not-exist'), isFalse);
    });

    test('删除当前会话自动切到最近更新的会话', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      final a = c.activeId;
      c.appendToActive([_msg('user', 'A', 10)], now: 10);
      final b = c.create(now: 20);
      c.appendToActive([_msg('user', 'B', 20)], now: 21);
      expect(c.activeId, b);

      expect(c.delete(b), isTrue);
      expect(c.activeId, a);
      expect(c.ordered.length, 1);
      expect(c.delete('missing'), isFalse);
    });

    test('删除最后一个会话会自动补一个空会话', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      final oldId = c.activeId;
      c.delete(oldId);
      expect(c.ordered.length, 1);
      expect(c.active!.title, '新对话');
      expect(c.activeId, isNot(oldId));
    });

    test('清空当前会话保留会话但重置标题与消息', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      final id = c.activeId;
      c.appendToActive([_msg('user', '明天跑步', 30)], now: 30);
      c.clearActive(now: 40);
      expect(c.activeId, id);
      expect(c.active!.title, '新对话');
      expect(c.messages, isEmpty);
      expect(c.active!.updatedAt, 40);
    });

    test('单会话消息超过 200 条时截断最早的', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      c.appendToActive(
          List.generate(210, (i) => _msg('user', 'm$i', i)), now: 999);
      expect(c.messages.length, 200);
      expect(c.messages.first.content, 'm10');
      expect(c.messages.last.content, 'm209');
    });

    test('超过 20 个会话时裁掉最旧的', () {
      final sessions = List.generate(
        25,
        (i) => ChatSession(
          id: 'c-$i',
          title: 's$i',
          messages: const [],
          updatedAt: i + 1,
        ),
      );
      final c = ChatSessions(sessions: sessions, activeId: 'c-1');
      c.create(now: 100000); // 触发裁剪，当前切到新会话
      expect(c.ordered.length, 20);
      expect(c.activeId, startsWith('c-100000'));
      expect(c.ordered.first.id, c.activeId);
      expect(c.ordered.map((s) => s.id), isNot(contains('c-0')));
      expect(c.ordered.map((s) => s.id), isNot(contains('c-1')));
    });

    test('toJson / fromJson 保留 activeId 与会话内容', () {
      final c = ChatSessions(sessions: const [], activeId: '');
      c.appendToActive([_msg('user', '测试', 1)], now: 1);
      final id = c.activeId;
      final back = ChatSessions.fromJson(c.toJson());
      expect(back.activeId, id);
      expect(back.messages.single.content, '测试');
    });
  });
}
