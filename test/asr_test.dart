import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fitstreak/application/providers/asr_providers.dart';
import 'package:fitstreak/application/services/asr_service.dart';

void main() {
  group('session.create 事件', () {
    test('使用豆包 realtime 2.0 模型与 16k PCM', () {
      final m = buildAsrSessionCreate(silenceMs: 1000);
      expect(m['type'], 'session.create');
      final session = m['session'] as Map;
      final audio = session['audio'] as Map;
      final input = audio['input'] as Map;
      final format = input['format'] as Map;
      expect(format['type'], 'pcm');
      expect(format['rate'], 16000);
      final transcription = input['transcription'] as Map;
      expect(transcription['model'], 'seed-asr-realtime-2.0');
      final vad = input['turn_detection'] as Map;
      expect(vad['type'], 'server_vad');
      expect(vad['silence_duration_ms'], 1000);
    });
  });

  group('音频追加事件', () {
    test('音频以 Base64 编码', () {
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      final m = buildAsrAppend('evt_1', bytes);
      expect(m['type'], 'input_audio_buffer.append');
      expect(m['event_id'], 'evt_1');
      expect(m['audio'], base64Encode(bytes));
    });
  });

  group('结果解析', () {
    test('临时结果 → 非定稿文本', () {
      final m = jsonDecode(
              '{"type":"conversation.item.input_audio_transcription.partial","partial_transcript":"我想查询订单"}')
          as Map<String, dynamic>;
      expect(parseAsrTranscript(m), '我想查询订单');
      expect(isAsrFinalEvent(m), isFalse);
    });

    test('定稿结果 → 定稿文本', () {
      final m = jsonDecode(
              '{"type":"conversation.item.input_audio_transcription.completed","transcript":"我想查询订单。"}')
          as Map<String, dynamic>;
      expect(parseAsrTranscript(m), '我想查询订单。');
      expect(isAsrFinalEvent(m), isTrue);
    });

    test('空文本 / 非结果事件返回 null', () {
      expect(
          parseAsrTranscript({
            'type': 'conversation.item.input_audio_transcription.completed',
            'transcript': '   '
          }),
          isNull);
      expect(parseAsrTranscript({'type': 'session.created'}), isNull);
      expect(parseAsrTranscript({'type': 'error'}), isNull);
    });
  });

  group('错误映射', () {
    test('鉴权失败', () {
      expect(mapAsrError('401', 'invalid api key'), contains('鉴权失败'));
    });

    test('WebSocket 握手 403 归为鉴权失败而不是网络错误', () {
      const raw = 'WebSocketException: Connection to '
          'https://openspeech.bytedance.com:0/api/v3/speech-to-text/realtime# '
          'was not upgraded to websocket, HTTP status code: 403';
      final msg = mapAsrError(null, raw);
      expect(msg, contains('鉴权失败'));
      expect(msg, contains('403'));
      expect(msg, contains('sk-'));
      expect(msg, isNot(contains('请检查网络')));
    });
    test('额度用完', () {
      expect(mapAsrError('429', 'quota exceeded'), contains('额度'));
    });
    test('空音频', () {
      expect(mapAsrError('45000002', 'empty audio'), contains('没听到声音'));
    });
    test('网络错误', () {
      expect(mapAsrError(null, 'network error'), contains('网络'));
    });
  });

  group('配置可用性', () {
    test('开关关闭或 Key 为空 → 不可用', () {
      expect(
          const AsrConfig(enabled: false, apiKey: 'k').usable, isFalse);
      expect(const AsrConfig(enabled: true, apiKey: '').usable, isFalse);
      expect(const AsrConfig(enabled: true, apiKey: '   ').usable, isFalse);
    });
    test('开关开启且 Key 非空 → 可用', () {
      expect(const AsrConfig(enabled: true, apiKey: 'key').usable, isTrue);
    });
  });
}
