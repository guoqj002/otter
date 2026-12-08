import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// 麦克风权限结果，交给 UI 决定如何提示 / 引导
enum MicPermissionState {
  granted, // 已授权，可以开始识别
  denied, // 被拒绝但还能再弹系统框（用户点「允许」即可）
  permanentlyDenied, // 勾选了「不再询问」，只能去系统设置页开启
  requestTimeout, // 厂商系统没有响应权限弹窗（荣耀/华为部分机型）
}

/// 把 permission_handler 的状态归约成 UI 三态（纯函数，便于单测）
MicPermissionState micStateFrom(bool isGranted, bool isPermanentlyDenied) =>
    isGranted
        ? MicPermissionState.granted
        : isPermanentlyDenied
            ? MicPermissionState.permanentlyDenied
            : MicPermissionState.denied;

/// 语音识别引擎的诊断信息（供设置页/聊天页展示与引导）
class SttInfo {
  const SttInfo({
    required this.ready,
    required this.hasChineseLocale,
    required this.localeId,
    this.timedOut = false,
  });

  /// 引擎是否初始化成功（false 表示设备没有任何可用识别服务）
  final bool ready;

  /// 设备返回的 locale 列表里是否有中文。
  /// 注意：这里只反映「设备端识别器」，在线识别支持的语言无法通过 API 枚举。
  final bool hasChineseLocale;

  /// 实际下发给识别引擎的 locale
  final String localeId;

  /// 平台调用超时（荣耀/华为等机型上系统语音服务可能长时间不返回）
  final bool timedOut;
}

/// 归一化 locale 标识：zh_CN / zh-CN / cmn-Hans_CN 统一成小写连字符形式，
/// 便于在不同厂商的写法之间做匹配（纯函数，便于单测）。
String normalizeLocale(String s) => s.replaceAll('_', '-').toLowerCase();

/// 小獭的音色风格
///
/// 系统 TTS 没有「卡通音色」这个开关，只能靠三件事拼出来：
/// 1. **音高**（pitch）—— 决定「儿童 / 少女 / 成人」的听感，是最关键的一项；
/// 2. **语速**（rate）—— 偏快显活泼、偏慢显软萌；
/// 3. **语音包**（voice）—— 在中文本地语音里优先挑偏细偏亮的那个。
class OtterVoice {
  const OtterVoice({
    required this.id,
    required this.label,
    required this.desc,
    required this.pitch,
    required this.rate,
    this.voiceHints = const [],
  });

  /// 持久化用的稳定标识
  final String id;
  final String label;
  final String desc;

  /// 音高：系统默认 1.0，1.3 以上会明显偏「小孩/卡通」，超过 1.8 开始失真
  final double pitch;

  /// 语速：系统默认 0.5
  final double rate;

  /// 语音包名字的偏好关键词，命中越靠前越优先
  final List<String> voiceHints;

  /// 默认音色：清脆偏高的少女音，慢一点软一点
  static const cute = OtterVoice(
    id: 'cute',
    label: '萌系小獭',
    desc: '清脆偏高的少女音，软一点、慢一点',
    pitch: 1.45,
    rate: 0.50,
    voiceHints: ['ssa', 'ccc', 'female', 'child'],
  );

  /// 更尖更快，跳脱的调皮感
  static const playful = OtterVoice(
    id: 'playful',
    label: '活泼调皮',
    desc: '音调更高、语速更快，说话带点跳脱',
    pitch: 1.66,
    rate: 0.58,
    voiceHints: ['ssa', 'ccc', 'female'],
  );

  /// 像小朋友说话
  static const soft = OtterVoice(
    id: 'soft',
    label: '软萌童声',
    desc: '音调高、语速慢，像小朋友在念',
    pitch: 1.56,
    rate: 0.44,
    voiceHints: ['child', 'ssc', 'female', 'ccc'],
  );

  /// 仿蜡笔小新：音调偏高、语速拖慢，带点懒洋洋的腔调。
  /// （小新的原声是配音效果，系统 TTS 复刻不了，这里是风格近似）
  static const shinchan = OtterVoice(
    id: 'shinchan',
    label: '蜡笔小新',
    desc: '音调偏高、语速拖慢，懒洋洋的顽皮腔',
    pitch: 1.60,
    rate: 0.40,
    voiceHints: ['child', 'ssa', 'female'],
  );

  /// 不加工，听什么是什么
  static const natural = OtterVoice(
    id: 'natural',
    label: '标准朗读',
    desc: '系统默认音色，平稳不夸张',
    pitch: 1.0,
    rate: 0.5,
  );

  static const all = <OtterVoice>[cute, playful, soft, shinchan, natural];

  /// 按 id 查找，未知 id 回退到默认音色
  static OtterVoice byId(String? id) {
    for (final v in all) {
      if (v.id == id) return v;
    }
    return cute;
  }
}

/// 语音能力封装：系统语音识别（STT）+ 系统朗读（TTS）
///
/// 全部走手机系统能力：不额外消耗 AI token，也不需要任何第三方密钥。
/// 识别语言固定中文（zh-CN），播报语言与识别一致。
class VoiceService {
  VoiceService();

  static const MethodChannel _channel = MethodChannel('com.fitstreak.fitstreak/voice');

  /// 荣耀/华为等机型上系统语音服务可能长时间不返回，所有平台调用都设上限。
  static const Duration _permissionTimeout = Duration(seconds: 8);
  static const Duration _initTimeout = Duration(seconds: 8);
  static const Duration _localeTimeout = Duration(seconds: 4);
  static const Duration _listenTimeout = Duration(seconds: 8);
  static const Duration _settingsTimeout = Duration(seconds: 5);

  final SpeechToText _stt = SpeechToText();
  final FlutterTts _tts = FlutterTts();

  bool _sttReady = false;
  bool _ttsReady = false;

  /// 当前音色（默认萌系）
  OtterVoice _voice = OtterVoice.cute;

  /// 已真正下发给引擎的音色 id，null 表示还没下发
  String? _appliedVoiceId;

  OtterVoice get voice => _voice;

  // 当前听音会话的回调（speech_to_text 7.x 把错误/状态回调放在 initialize）
  void Function(String message)? _onError;
  void Function(bool listening)? _onStatus;

  /// 实际下发给识别引擎的 locale。不同厂商服务对 zh_CN / zh-CN / cmn-Hans-CN
  /// 的接受度不同，这里优先用设备自己列出的中文 locale。
  String _sttLocaleId = 'zh_CN';

  /// 设备返回的 locale 列表里是否存在中文（仅反映设备端识别器）
  bool _hasChineseLocale = false;

  String? _lastError;
  DateTime? _lastErrorAt;

  /// 上一次初始化是否超时（用于区分「没有服务」和「服务没响应」）
  bool _lastInitTimedOut = false;

  bool get isListening => _stt.isListening;

  /// 诊断识别引擎状态，供设置页展示「语音服务是否可用 / 是否支持中文」
  Future<SttInfo> inspectStt() async {
    final ready = await initStt();
    return SttInfo(
      ready: ready,
      hasChineseLocale: _hasChineseLocale,
      localeId: _sttLocaleId,
      timedOut: _lastInitTimedOut,
    );
  }

  /// 打开系统「语音输入 / 输入法」设置页，让用户安装或切换支持中文的语音服务。
  /// 国内设备常见情况是系统默认识别服务为 Google，离线/在线都不可用，
  /// 需要在系统设置里改用讯飞/百度/搜狗/厂商自带语音。
  Future<bool> openVoiceInputSettings() async {
    try {
      return await _channel
              .invokeMethod<bool>('openVoiceInputSettings')
              .timeout(_settingsTimeout) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 错误去重：speech_to_text 在 cancelOnError 下可能连续抛同一错误，
  /// 600ms 内的相同提示只回调一次，避免重复 toast。
  void _emitError(String message) {
    final now = DateTime.now();
    if (message == _lastError &&
        _lastErrorAt != null &&
        now.difference(_lastErrorAt!).inMilliseconds < 600) {
      return;
    }
    _lastError = message;
    _lastErrorAt = now;
    _onError?.call(message);
  }

  // ------------------------------------------------------------- 语音识别

  /// 主动申请麦克风权限（不依赖 speech_to_text 内部那次申请）。
  /// 这样即使用户之前拒绝过、或勾了「不再询问」，也能明确给出引导方向。
  Future<MicPermissionState> requestMicPermission() async {
    try {
      final status = await ph.Permission.microphone
          .request()
          .timeout(_permissionTimeout);
      return micStateFrom(status.isGranted, status.isPermanentlyDenied);
    } on TimeoutException {
      // 部分荣耀/华为机型权限弹窗由厂商系统接管，插件长时间拿不到结果。
      // 不在这里死等，交给 UI 引导用户去系统设置手动开启。
      return MicPermissionState.requestTimeout;
    } catch (_) {
      // 插件异常时再读一次当前状态，仍失败则按超时处理，避免 UI 永久转圈。
      try {
        final status = await ph.Permission.microphone
            .status
            .timeout(_permissionTimeout);
        return micStateFrom(status.isGranted, status.isPermanentlyDenied);
      } on TimeoutException {
        return MicPermissionState.requestTimeout;
      } catch (_) {
        return MicPermissionState.requestTimeout;
      }
    }
  }

  /// 跳转到系统设置页（引导用户手动开启被永久拒绝的权限）
  Future<bool> openAppSettings() => ph.openAppSettings();

  /// 初始化识别引擎。返回是否可用。
  ///
  /// 注意：这里不缓存失败结果。权限被拒绝时 `_sttReady` 会保持 false，
  /// 用户去系统设置授权回来后能重新初始化（修复授权后仍不可用的问题）。
  Future<bool> initStt() async {
    if (_sttReady) return true;
    _lastInitTimedOut = false;
    try {
      _sttReady = await _stt
          .initialize(
            onError: (SpeechRecognitionError e) =>
                _emitError(_mapError(e.errorMsg)),
            onStatus: (s) => _onStatus?.call(s == 'listening'),
            debugLogging: false,
          )
          .timeout(_initTimeout);
      if (_sttReady) await _resolveChineseLocale();
      return _sttReady;
    } on TimeoutException {
      _sttReady = false;
      _lastInitTimedOut = true;
      return false;
    } catch (_) {
      _sttReady = false;
      return false;
    }
  }

  /// 从设备列出的 locale 里挑一个中文的，作为 listen 的 localeId。
  /// 不同服务写法不一（zh_CN / zh-CN / cmn-Hans-CN），做归一化匹配后
  /// 回传设备原始标识，避免硬编码格式被某些服务拒绝。
  Future<void> _resolveChineseLocale() async {
    try {
      final list = await _stt.locales().timeout(_localeTimeout);
      if (list.isEmpty) return;
      for (final target in const ['zh-CN', 'cmn-Hans-CN', 'zh-Hans-CN']) {
        for (final l in list) {
          if (normalizeLocale(l.localeId) == normalizeLocale(target)) {
            _sttLocaleId = l.localeId;
            _hasChineseLocale = true;
            return;
          }
        }
      }
      for (final l in list) {
        final n = normalizeLocale(l.localeId);
        if (n.startsWith('zh') || n.startsWith('cmn')) {
          _sttLocaleId = l.localeId;
          _hasChineseLocale = true;
          return;
        }
      }
    } on TimeoutException {
      // locale 查询超时不否定引擎本身，只是退回默认 zh_CN。
      _lastInitTimedOut = true;
    } catch (_) {/* 设备没返回 locale 列表时保持默认 zh_CN */}
  }

  /// 开始聆听；[onResult] 会收到临时结果（isFinal=false）与最终结果，
  /// [onStatus] 用于同步「是否正在聆听」的 UI 状态
  Future<bool> startListening({
    required void Function(String text, bool isFinal) onResult,
    required void Function(String message) onError,
    void Function(bool listening)? onStatus,
  }) async {
    _onError = onError;
    _onStatus = onStatus;
    final ok = await initStt();
    if (!ok) {
      _emitError(_lastInitTimedOut
          ? '系统语音服务响应超时，请改用「云端语音识别」或直接用键盘输入'
          : '这台设备没有可用的语音识别服务，请在「语音设置」里安装/开启中文语音输入');
      return false;
    }
    try {
      await _stt
          .listen(
            listenOptions: SpeechListenOptions(
              localeId: _sttLocaleId,
              listenMode: ListenMode.dictation,
              partialResults: true,
              cancelOnError: true,
              listenFor: const Duration(seconds: 30),
              pauseFor: const Duration(seconds: 3),
            ),
            onResult: (SpeechRecognitionResult r) =>
                onResult(r.recognizedWords, r.finalResult),
          )
          .timeout(_listenTimeout);
      return true;
    } on TimeoutException {
      // 超时后尽量清理挂起的会话，避免下次调用卡在 busy。
      unawaited(cancelListening());
      _emitError('语音识别启动超时：系统语音服务没有响应，请改用「云端语音识别」或键盘输入');
      return false;
    } catch (_) {
      _emitError('语音识别启动失败，请稍后再试');
      return false;
    }
  }

  Future<void> stopListening() async {
    try {
      if (_stt.isListening) await _stt.stop();
    } catch (_) {/* 忽略 */}
  }

  Future<void> cancelListening() async {
    try {
      if (_stt.isListening) await _stt.cancel();
    } catch (_) {/* 忽略 */}
  }

  static String _mapError(String code) => switch (code) {
        'error_no_match' => '没听清，再说一次吧',
        'error_speech_timeout' => '没听到声音，点麦克风再试一次',
        'error_network' || 'error_network_timeout' =>
          '系统语音服务连接失败：可能没网，或设备缺少可用的中文语音识别服务，'
          '点「语音设置」安装/切换中文语音输入法，或直接用键盘输入',
        'error_permission' || 'error_insufficient_permissions' =>
          '没有麦克风权限，请在弹窗里允许录音，或到系统设置里开启',
        'error_busy' => '语音识别正忙，稍后再试',
        'error_language_not_supported' => '系统缺少中文语音识别，请先安装中文语音包',
        _ => '语音识别出错了，请再试一次',
      };

  // ------------------------------------------------------------- 朗读

  Future<void> initTts() async {
    if (!_ttsReady) {
      try {
        await _tts.awaitSpeakCompletion(true);
        _ttsReady = true;
      } catch (_) {
        _ttsReady = false;
      }
    }
    if (_appliedVoiceId != _voice.id) await applyVoiceStyle(_voice);
  }

  /// 切换音色：把音高、语速、语音包一起下发（幂等，同一音色不重复设置）
  Future<void> applyVoiceStyle(OtterVoice v) async {
    _voice = v;
    if (_appliedVoiceId == v.id) return;
    try {
      await _tts.setLanguage('zh-CN');
      await _tts.setPitch(v.pitch);
      await _tts.setSpeechRate(v.rate);
      final pick = await _pickVoiceName(v);
      if (pick != null) {
        await _tts.setVoice({'name': pick, 'locale': 'zh-CN'});
      }
    } catch (_) {
      // 语音包切换失败不影响朗读，继续用引擎默认音色 + 音高/语速
    }
    _appliedVoiceId = v.id;
  }

  /// 在中文本地语音里挑一个最贴近「可爱」的：按 [OtterVoice.voiceHints] 打分，
  /// 纯语种占位项（`zh-CN-language` 之类）排在最后
  Future<String?> _pickVoiceName(OtterVoice v) async {
    if (v.voiceHints.isEmpty) return null;
    try {
      final raw = await _tts.getVoices;
      if (raw is! List) return null;
      String? best;
      var bestScore = 0;
      for (final e in raw) {
        if (e is! Map) continue;
        final name = (e['name'] ?? '').toString();
        final locale = (e['locale'] ?? '').toString().toLowerCase();
        if (name.isEmpty) continue;
        if (!locale.startsWith('zh') && !locale.startsWith('cmn')) continue;
        final n = name.toLowerCase();
        var score = 0;
        for (var i = 0; i < v.voiceHints.length; i++) {
          if (n.contains(v.voiceHints[i])) score += (v.voiceHints.length - i) * 10;
        }
        if (n.contains('language')) score -= 5; // 占位项，音色不固定
        if (score > bestScore) {
          bestScore = score;
          best = name;
        }
      }
      return best;
    } catch (_) {
      return null;
    }
  }

  /// 试听用的示例句（本身也写成小獭的口吻）
  static const previewText =
      '主人你好呀，我是小獭，今天也一起把账记好、把习惯坚持下来吧！';

  /// 试听某个音色：切换到该音色并念一句示例
  Future<bool> preview(OtterVoice v) async {
    _voice = v;
    await initTts(); // 内部会检测到音色变化并下发参数
    return speak(previewText);
  }

  /// 朗读一段文本（自动清洗 Markdown / 指令块 / emoji）
  Future<bool> speak(String raw) async {
    final text = ttsClean(raw);
    if (text.isEmpty) return false;
    await initTts();
    try {
      await _tts.stop();
      await _tts.speak(text);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopSpeaking() async {
    try {
      await _tts.stop();
    } catch (_) {/* 忽略 */}
  }

  void dispose() {
    _stt.cancel();
    _tts.stop();
  }
}

/// 朗读前的文本清洗：去掉指令块、Markdown 标记与 emoji，
/// 只留适合念出来的中文句子
String ttsClean(String raw) {
  var s = raw;
  // 指令块整体去掉
  s = s.replaceAll(RegExp(r'```otter[\s\S]*?```'), ' ');
  // 其他代码块
  s = s.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  // Markdown 标题/加粗/列表/引用/行内代码
  s = s.replaceAll(RegExp(r'[#*`>_~]'), ' ');
  // 链接 [text](url) → text
  s = s.replaceAllMapped(
      RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '');
  // 合并空白
  s = s.replaceAll(RegExp(r'\s+'), ' ');
  // emoji 与变体选择符
  s = s.replaceAll(
      RegExp(r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}]',
          unicode: true),
      '');
  return s.trim();
}
