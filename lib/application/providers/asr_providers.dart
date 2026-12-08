import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/asr_service.dart';

const _kAsrEnabled = 'cloud_asr_enabled';
const _kAsrApiKey = 'cloud_asr_api_key';

/// 火山引擎流式 ASR 配置
class AsrConfig {
  const AsrConfig({required this.enabled, required this.apiKey});

  final bool enabled;
  final String apiKey;

  /// 配置完整且已开启 -> 使用云端识别
  bool get usable => enabled && apiKey.trim().isNotEmpty;

  AsrConfig copyWith({bool? enabled, String? apiKey}) => AsrConfig(
        enabled: enabled ?? this.enabled,
        apiKey: apiKey ?? this.apiKey,
      );
}

final asrConfigProvider =
    StateNotifierProvider<AsrConfigNotifier, AsrConfig>((ref) {
  return AsrConfigNotifier();
});

class AsrConfigNotifier extends StateNotifier<AsrConfig> {
  AsrConfigNotifier() : super(const AsrConfig(enabled: false, apiKey: '')) {
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    state = AsrConfig(
      enabled: p.getBool(_kAsrEnabled) ?? false,
      apiKey: p.getString(_kAsrApiKey) ?? '',
    );
  }

  Future<void> setEnabled(bool v) async {
    state = state.copyWith(enabled: v);
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kAsrEnabled, v);
  }

  Future<void> setApiKey(String v) async {
    state = state.copyWith(apiKey: v.trim());
    final p = await SharedPreferences.getInstance();
    await p.setString(_kAsrApiKey, state.apiKey);
  }
}

/// 云端 ASR 服务单例
final volcAsrServiceProvider = Provider<VolcAsrService>((ref) {
  final svc = VolcAsrService();
  ref.onDispose(svc.dispose);
  return svc;
});
