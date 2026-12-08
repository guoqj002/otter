package com.fitstreak.fitstreak

import android.content.Intent
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// local_auth（指纹解锁）要求宿主 Activity 为 FragmentActivity
class MainActivity : FlutterFragmentActivity() {
  companion object {
    private const val VOICE_CHANNEL = "com.fitstreak.fitstreak/voice"
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VOICE_CHANNEL)
      .setMethodCallHandler { call, result ->
        if (call.method == "openVoiceInputSettings") {
          result.success(openVoiceInputSettings())
        } else {
          result.notImplemented()
        }
      }
  }

  /// 打开系统语音输入设置。不同 ROM 的 action 支持情况不一，逐级回退，
  /// 让用户能安装/切换支持中文的语音识别服务（讯飞/百度/搜狗/厂商自带）。
  private fun openVoiceInputSettings(): Boolean {
    val candidates = listOf(
      Intent(Settings.ACTION_VOICE_INPUT_SETTINGS),
      Intent(Settings.ACTION_INPUT_METHOD_SETTINGS),
      Intent(Settings.ACTION_SETTINGS),
    )
    for (intent in candidates) {
      try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        return true
      } catch (e: Exception) {
        // 当前 action 不可用，尝试下一个
      }
    }
    return false
  }
}
