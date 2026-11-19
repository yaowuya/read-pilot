package dev.readpilot.read_pilot

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity(), TextToSpeech.OnInitListener {
    companion object {
        private const val READ_ALOUD_CHANNEL = "dev.readpilot.read_pilot/read_aloud"
        private const val MAX_READ_ALOUD_CHARACTERS = 8000
    }

    private var channel: MethodChannel? = null
    private var textToSpeech: TextToSpeech? = null
    private var ready = false
    private data class Utterance(val id: String, val text: String, val rate: Float, val result: MethodChannel.Result)
    // Accessed on the UI thread. Speech callbacks carry their original id, so
    // delayed onDone/onError after a seek cannot resolve the next request.
    private var utterance: Utterance? = null
    private var utteranceSequence = 0L

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.readpilot.read_pilot/download_network")
            .setMethodCallHandler { call, result ->
                if (call.method == "activeWifi") result.success(activeWifi()) else result.notImplemented()
            }
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, READ_ALOUD_CHANNEL)
        channel?.setMethodCallHandler(::handleReadAloudCall)
    }

    // Read the active route only. A nearby Wi-Fi interface (or a VPN) is not proof that a download uses Wi-Fi.
    private fun activeWifi(): Boolean? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return null
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        return try {
            val network = manager.activeNetwork ?: return null
            val caps = manager.getNetworkCapabilities(network) ?: return null
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
                !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        } catch (_: SecurityException) {
            null
        }
    }

    private fun handleReadAloudCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "speak" -> {
                val text = call.argument<String>("text")?.trim().orEmpty()
                if (text.isEmpty() || text.length > MAX_READ_ALOUD_CHARACTERS) {
                    result.error("invalid_text", "朗读文本无效或超过安全上限。", null)
                    return
                }
                val rate = call.argument<Number>("rate")?.toDouble() ?: 1.0
                if (rate !in 0.75..2.0 || !rate.isFinite()) {
                    result.error("invalid_rate", "朗读速度不受支持。", null)
                    return
                }
                startSpeak(text, rate.toFloat(), result)
            }
            "stop" -> {
                cancelUtterance()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun cancelUtterance() {
        val previous = utterance ?: return
        utterance = null
        textToSpeech?.stop()
        previous.result.error("cancelled", "朗读已停止。", null)
    }

    private fun startSpeak(text: String, rate: Float, result: MethodChannel.Result) {
        cancelUtterance()
        val next = Utterance("read-pilot-${++utteranceSequence}", text, rate, result)
        utterance = next
        val engine = textToSpeech
        if (engine == null) {
            textToSpeech = TextToSpeech(this, this)
        } else if (ready) {
            speakWithEngine(engine, next)
        }
    }

    override fun onInit(status: Int) {
        // Construction can report failure synchronously, before textToSpeech
        // has been assigned. Always queue initialization on the main thread.
        android.os.Handler(mainLooper).post { initializeVoice(status) }
    }

    private fun initializeVoice(status: Int) {
        val engine = textToSpeech ?: return
        if (status != TextToSpeech.SUCCESS) {
            failPending("unavailable", "设备未提供可用的本机朗读服务。")
            return
        }
        val language = engine.setLanguage(Locale.SIMPLIFIED_CHINESE)
        if (language == TextToSpeech.LANG_MISSING_DATA || language == TextToSpeech.LANG_NOT_SUPPORTED) {
            failPending("language_unavailable", "设备未安装可用的中文本机语音。")
            return
        }
        // Do not pass book text to voices which require a network connection.
        val localVoice = engine.voice?.takeIf { !it.isNetworkConnectionRequired && it.locale.language == "zh" }
            ?: engine.voices?.firstOrNull { !it.isNetworkConnectionRequired && it.locale.language == "zh" }
        if (localVoice == null || engine.setVoice(localVoice) != TextToSpeech.SUCCESS) {
            failPending("language_unavailable", "设备未安装可离线使用的中文语音。")
            return
        }
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = Unit
            override fun onDone(utteranceId: String?) = finishUtterance(utteranceId, true)
            override fun onStop(utteranceId: String?, interrupted: Boolean) = finishUtterance(utteranceId, false)
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) = finishUtterance(utteranceId, false)
            override fun onError(utteranceId: String?, errorCode: Int) = finishUtterance(utteranceId, false)
        })
        ready = true
        utterance?.let { speakWithEngine(engine, it) }
    }

    private fun finishUtterance(id: String?, success: Boolean) = runOnUiThread {
        val current = utterance ?: return@runOnUiThread
        if (current.id != id) return@runOnUiThread
        utterance = null
        if (success) current.result.success(null)
        else current.result.error("speak_failed", "设备无法完成本机朗读。", null)
    }

    private fun speakWithEngine(engine: TextToSpeech, item: Utterance) {
        if (engine.setSpeechRate(item.rate) != TextToSpeech.SUCCESS ||
            engine.speak(item.text, TextToSpeech.QUEUE_FLUSH, null, item.id) != TextToSpeech.SUCCESS) {
            finishUtterance(item.id, false)
        }
    }

    private fun failPending(code: String, message: String) {
        utterance?.result?.error(code, message, null)
        utterance = null
        ready = false
        textToSpeech?.shutdown()
        textToSpeech = null
    }

    override fun onDestroy() {
        cancelUtterance()
        channel?.setMethodCallHandler(null)
        textToSpeech?.shutdown()
        textToSpeech = null
        super.onDestroy()
    }
}
