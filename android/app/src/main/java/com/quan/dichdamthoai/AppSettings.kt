package com.quan.dichdamthoai

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.mutableStateOf
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import uniffi.dichcore.EngineKind
import uniffi.dichcore.Language
import uniffi.dichcore.QwenRegion
import uniffi.dichcore.TranslatorConfig
import uniffi.dichcore.supportedLanguages
import java.io.File

/** Cài đặt: key lưu mã hoá (EncryptedSharedPreferences), phần còn lại SharedPreferences.
 *  Mỗi giá trị là state của Compose nên giao diện tự cập nhật. */
class AppSettings(context: Context) {
    private val prefs: SharedPreferences = context.getSharedPreferences("settings", Context.MODE_PRIVATE)
    private val secure: SharedPreferences = try {
        EncryptedSharedPreferences.create(
            context,
            "keys",
            MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    } catch (e: Exception) {
        // Hiếm gặp (keystore hỏng): dùng tạm prefs thường để app vẫn chạy.
        context.getSharedPreferences("keys_fallback", Context.MODE_PRIVATE)
    }

    val historyDir: String = File(context.filesDir, "history").absolutePath

    private inner class Str(private val p: SharedPreferences, private val key: String, def: String) {
        val state = mutableStateOf(p.getString(key, def) ?: def)
        var value: String
            get() = state.value
            set(v) {
                state.value = v
                p.edit().putString(key, v).apply()
            }
    }

    private inner class Bool(private val key: String, def: Boolean) {
        val state = mutableStateOf(prefs.getBoolean(key, def))
        var value: Boolean
            get() = state.value
            set(v) {
                state.value = v
                prefs.edit().putBoolean(key, v).apply()
            }
    }

    private inner class Flt(private val key: String, def: Float) {
        val state = mutableStateOf(prefs.getFloat(key, def))
        var value: Float
            get() = state.value
            set(v) {
                state.value = v
                prefs.edit().putFloat(key, v).apply()
            }
    }

    private val _engine = Str(prefs, "engine", "soniox")
    private val _langA = Str(prefs, "langA", "vi")
    private val _langB = Str(prefs, "langB", "ja")
    private val _region = Str(prefs, "qwenRegion", "intl")
    private val _model = Str(prefs, "qwenModel", "qwen3.7-plus")
    private val _soniox = Str(secure, "soniox", "")
    private val _qwen = Str(secure, "qwen", "")
    private val _furigana = Bool("showFurigana", true)
    private val _hiraLine = Bool("showHiraganaLine", false)
    private val _scale = Flt("textScale", 1.0f)

    var engineRaw: String get() = _engine.value; set(v) { _engine.value = v }
    var langA: String get() = _langA.value; set(v) { _langA.value = v }
    var langB: String get() = _langB.value; set(v) { _langB.value = v }
    var qwenRegionRaw: String get() = _region.value; set(v) { _region.value = v }
    var qwenModel: String get() = _model.value; set(v) { _model.value = v }
    var sonioxKey: String get() = _soniox.value; set(v) { _soniox.value = v.trim() }
    var qwenKey: String get() = _qwen.value; set(v) { _qwen.value = v.trim() }
    var showFurigana: Boolean get() = _furigana.value; set(v) { _furigana.value = v }
    var showHiraganaLine: Boolean get() = _hiraLine.value; set(v) { _hiraLine.value = v }
    var textScale: Float get() = _scale.value; set(v) { _scale.value = v }

    val engine: EngineKind get() = if (engineRaw == "qwen") EngineKind.QWEN else EngineKind.SONIOX
    val qwenRegion: QwenRegion get() = if (qwenRegionRaw == "cn") QwenRegion.CHINA_MAINLAND else QwenRegion.INTERNATIONAL

    val hasKeyForEngine: Boolean
        get() = when (engine) {
            EngineKind.SONIOX -> sonioxKey.isNotEmpty()
            EngineKind.QWEN -> qwenKey.isNotEmpty()
            EngineKind.LOCAL -> false // bản offline hiện chỉ có trên iPhone
        }

    fun makeConfig() = TranslatorConfig(
        engine = engine,
        sonioxApiKey = sonioxKey,
        qwenApiKey = qwenKey,
        qwenRegion = qwenRegion,
        qwenTranslateModel = qwenModel,
        langA = langA,
        langB = langB,
        historyDir = historyDir,
    )

    /** Đổi engine/ngôn ngữ/key ⇒ phải tạo hội thoại mới. */
    val configSignature: String
        get() = "$engineRaw|$langA|$langB|$qwenRegionRaw|$qwenModel|${sonioxKey.hashCode()}|${qwenKey.hashCode()}"
}

object Lang {
    val all: List<Language> by lazy { supportedLanguages() }

    fun name(code: String): String = all.firstOrNull { it.code == code }?.name ?: code.uppercase()

    fun flag(code: String): String = when (code) {
        "vi" -> "🇻🇳"; "ja" -> "🇯🇵"; "en" -> "🇬🇧"; "zh" -> "🇨🇳"; "ko" -> "🇰🇷"
        "th" -> "🇹🇭"; "id" -> "🇮🇩"; "ms" -> "🇲🇾"; "tl" -> "🇵🇭"; "fr" -> "🇫🇷"
        "de" -> "🇩🇪"; "es" -> "🇪🇸"; "pt" -> "🇵🇹"; "it" -> "🇮🇹"; "ru" -> "🇷🇺"
        "hi" -> "🇮🇳"; else -> "🌐"
    }
}
