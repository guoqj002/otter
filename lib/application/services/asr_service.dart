import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:record/record.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// 火山引擎「流式语音识别 2.0」（豆包同源）WebSocket 实时转写。
///
/// 协议：纯 JSON 文本帧 + Base64 音频，服务端 VAD 自动断句。
/// 与系统 speech_to_text 相比，不依赖设备自带语音服务，只要能联网就能识别。
/// 音频仅作为识别请求发送到火山引擎，不落盘、不写入本地数据库。

/// ASR 识别结果 / 错误，交给 UI 决定如何展示
class AsrResult {
  const AsrResult({this.text = '', this.isFinal = false, this.error});

  /// 当前识别到的文本（临时或定稿）
  final String text;

  /// 是否定稿文本
  final bool isFinal;

  /// 错误信息（null 表示正常）
  final String? error;

  bool get ok => error == null;
}

/// 把服务端错误映射成中文提示（纯函数，便于单测）
String mapAsrError(String? code, String? message) {
  final c = (code ?? '').toString();
  final raw = (message ?? '').toString().trim();
  final lower = raw.toLowerCase();
  final detail = raw.isEmpty ? '' : '（$raw）';
  if (c.contains('401') ||
      c.contains('403') ||
      lower.contains('401') ||
      lower.contains('403') ||
      lower.contains('api key') ||
      lower.contains('unauthorized') ||
      lower.contains('forbidden')) {
    // WebSocketException 的 403 经常出现在异常文本里而不是 code 字段，
    // 这里明确区分鉴权与网络，避免误导用户去反复检查网络。
    return '语音识别鉴权失败（HTTP 403/401）：请确认已在「语音技术控制台」开通'
        '「流式语音识别 2.0」，并填入该控制台的 API Key；'
        '不要用方舟/AI 模型的 sk- Key，且服务与 Key 必须在同一个项目下。$detail';
  }
  if (c.contains('429') ||
      raw.toLowerCase().contains('quota') ||
      raw.toLowerCase().contains('limit')) {
    return '语音识别额度已用完或请求过于频繁，请稍后再试$detail';
  }
  if (c.contains('45000002') || raw.toLowerCase().contains('empty audio')) {
    return '没听到声音，请靠近麦克风再说一次';
  }
  if (raw.toLowerCase().contains('network') ||
      raw.toLowerCase().contains('connect')) {
    return '无法连接语音识别服务，请检查网络后重试$detail';
  }
  if (c.isNotEmpty) return '语音识别失败（$c）$detail';
  return '语音识别出错了${detail.isEmpty ? '' : '：$raw'}';
}

/// 从服务端 JSON 事件提取识别文本（纯函数，便于单测）
/// 返回 null 表示该事件不含可展示文本。
String? parseAsrTranscript(Map<String, dynamic> event) {
  final type = event['type']?.toString();
  if (type == 'conversation.item.input_audio_transcription.partial') {
    final v = event['partial_transcript']?.toString() ?? '';
    return v.trim().isEmpty ? null : v;
  }
  if (type == 'conversation.item.input_audio_transcription.completed') {
    final v = event['transcript']?.toString() ?? '';
    return v.trim().isEmpty ? null : v;
  }
  return null;
}

/// 事件是否为一句话的最终定稿（纯函数，便于单测）
bool isAsrFinalEvent(Map<String, dynamic> event) =>
    event['type'] ==
    'conversation.item.input_audio_transcription.completed';

/// 构造 session.create 事件（纯函数，便于单测）
Map<String, dynamic> buildAsrSessionCreate({int silenceMs = 800}) => {
      'type': 'session.create',
      'event_id': 'evt_create',
      'session': {
        'type': 'transcription',
        'audio': {
          'input': {
            'format': {'type': 'pcm', 'rate': 16000},
            'transcription': {
              'model': 'seed-asr-realtime-2.0',
              'delay': 'high',
            },
            'turn_detection': {
              'type': 'server_vad',
              'silence_duration_ms': silenceMs,
            },
          },
        },
      },
    };

/// 构造音频追加事件（纯函数，便于单测）
Map<String, dynamic> buildAsrAppend(String eventId, Uint8List chunk) => {
      'type': 'input_audio_buffer.append',
      'event_id': eventId,
      'audio': base64Encode(chunk),
    };

/// 火山引擎流式 ASR 客户端
class VolcAsrService {
  VolcAsrService();

  static const endpoint =
      'wss://openspeech.bytedance.com/api/v3/speech-to-text/realtime';

  final AudioRecorder _recorder = AudioRecorder();
  WebSocketChannel? _channel;
  StreamSubscription<Uint8List>? _recordSub;
  Timer? _closeTimer;
  int _seq = 0;
  bool _running = false;
  bool _created = false;

  bool get isListening => _running;

  String _eventId() => 'evt_${++_seq}';

  /// 开始识别。
  ///
  /// [apiKey] 火山引擎控制台「流式语音识别 2.0」的 API Key。
  /// 结果经 [onResult] 回调：临时文本 isFinal=false，定稿 isFinal=true。
  Future<bool> start({
    required String apiKey,
    required void Function(AsrResult result) onResult,
    int silenceMs = 800,
  }) async {
    if (_running || apiKey.trim().isEmpty) return false;
    try {
      if (!await _recorder.hasPermission()) {
        onResult(const AsrResult(error: '没有麦克风权限，请在系统设置里开启'));
        return false;
      }

      _running = true;
      _created = false;
      _seq = 0;

      final channel = IOWebSocketChannel.connect(
        Uri.parse(endpoint),
        headers: {'X-Api-Key': apiKey.trim()},
      );
      _channel = channel;

      channel.stream.listen(
        (data) => _onServerMessage(data, onResult),
        onError: (e) {
          onResult(AsrResult(error: mapAsrError(null, e.toString())));
          _finish();
        },
        onDone: () => _finish(),
        cancelOnError: false,
      );

      channel.sink.add(jsonEncode(buildAsrSessionCreate(silenceMs: silenceMs)));
      return true;
    } catch (e) {
      onResult(AsrResult(error: mapAsrError(null, e.toString())));
      _running = false;
      await _cleanup();
      return false;
    }
  }

  void _onServerMessage(dynamic data, void Function(AsrResult result) onResult) {
    if (data is! String) return;
    Map<String, dynamic> event;
    try {
      event = jsonDecode(data) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final type = event['type']?.toString();

    if (type == 'error') {
      final err = (event['error'] as Map?) ?? const {};
      onResult(AsrResult(
        error: mapAsrError(err['code']?.toString(), err['message']?.toString()),
      ));
      _finish();
      return;
    }

    if (type == 'session.created') {
      _created = true;
      _startRecording(onResult);
      return;
    }

    if (type == 'session.closed') {
      _finish();
      return;
    }

    final text = parseAsrTranscript(event);
    if (text != null) {
      onResult(AsrResult(text: text, isFinal: isAsrFinalEvent(event)));
      if (isAsrFinalEvent(event)) _finish();
    }
  }

  Future<void> _startRecording(void Function(AsrResult result) onResult) async {
    if (!_running || !_created) return;
    try {
      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
      if (!_running) return;
      _recordSub = stream.listen(
        (chunk) {
          if (!_running || _channel == null) return;
          _channel!.sink.add(jsonEncode(buildAsrAppend(_eventId(), chunk)));
        },
        onError: (e) {
          onResult(AsrResult(error: '录音失败：${e.toString()}'));
          _finish();
        },
        cancelOnError: false,
      );
    } catch (e) {
      onResult(AsrResult(error: '录音启动失败：${e.toString()}'));
      _finish();
    }
  }

  /// 停止录音并通知服务端收尾（等待尾句结果，超时强制关闭）
  Future<void> stop() async {
    if (!_running) return;
    await _recordSub?.cancel();
    _recordSub = null;
    final ch = _channel;
    if (ch != null) {
      ch.sink.add(jsonEncode({
        'type': 'session.close',
        'event_id': _eventId(),
      }));
      _closeTimer = Timer(const Duration(seconds: 2), () {
        ch.sink.close();
        _finish();
      });
    }
  }

  void _finish() {
    _closeTimer?.cancel();
    _closeTimer = null;
    if (!_running) return;
    _running = false;
    _recordSub?.cancel();
    _recordSub = null;
  }

  Future<void> _cleanup() async {
    _closeTimer?.cancel();
    _closeTimer = null;
    await _recordSub?.cancel();
    _recordSub = null;
    await _channel?.sink.close();
    _channel = null;
  }

  Future<void> dispose() async {
    _running = false;
    await _cleanup();
    await _recorder.dispose();
  }
}
