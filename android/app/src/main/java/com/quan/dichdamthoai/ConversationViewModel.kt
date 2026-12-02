package com.quan.dichdamthoai

import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.ViewModel
import uniffi.dichcore.DichException
import uniffi.dichcore.SessionStatus
import uniffi.dichcore.Translator
import uniffi.dichcore.TranslatorListener
import uniffi.dichcore.TurnView

class ConversationViewModel : ViewModel() {
    val turns = mutableStateListOf<TurnView>()
    var status by mutableStateOf(SessionStatus.IDLE)
        private set
    var errorMessage by mutableStateOf<String?>(null)

    private var translator: Translator? = null
    private var signature = ""
    private val mic = MicCapture()
    private val main = Handler(Looper.getMainLooper())

    val isActive: Boolean get() = status != SessionStatus.IDLE

    /** Rust gọi về từ luồng nền → chuyển sang luồng chính (đúng thứ tự). */
    private val listener = object : TranslatorListener {
        override fun onStatus(status: SessionStatus) {
            main.post { applyStatus(status) }
        }

        override fun onTurn(turn: TurnView) {
            main.post {
                val i = turns.indexOfFirst { it.id == turn.id }
                if (i >= 0) turns[i] = turn else turns.add(turn)
            }
        }

        override fun onError(message: String) {
            main.post { errorMessage = message }
        }
    }

    private fun applyStatus(s: SessionStatus) {
        status = s
        if (s == SessionStatus.IDLE) mic.stop()
    }

    /** Bấm mic: đang nghe ⇒ dừng; đang nghỉ ⇒ nghe tiếp (cùng hội thoại nếu cài đặt không đổi). */
    fun toggle(settings: AppSettings) {
        if (isActive) {
            stop()
            return
        }
        if (!settings.hasKeyForEngine) {
            errorMessage = "Chưa nhập API key. Vào Cài đặt để nhập."
            return
        }
        try {
            if (translator == null || signature != settings.configSignature) {
                newConversation()
                translator = Translator(settings.makeConfig(), listener)
                signature = settings.configSignature
            }
            val t = translator ?: return
            t.start()
            mic.start { data -> t.pushAudio(data) }
        } catch (e: DichException) {
            mic.stop()
            translator?.stop()
            errorMessage = e.message?.removePrefix("msg=") ?: e.toString()
        } catch (e: Exception) {
            mic.stop()
            translator?.stop()
            errorMessage = e.message ?: e.toString()
        }
    }

    fun stop() {
        mic.stop()
        translator?.stop()
    }

    /** Cuộc hội thoại mới (cuộc cũ đã được lưu vào Lịch sử). */
    fun newConversation() {
        if (isActive) stop()
        translator?.destroy()
        translator = null
        signature = ""
        turns.clear()
    }

    override fun onCleared() {
        stop()
        super.onCleared()
    }
}
