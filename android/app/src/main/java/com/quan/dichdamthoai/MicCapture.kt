package com.quan.dichdamthoai

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder

/** Ghi âm micro: PCM 16-bit, 16 kHz, mono, gửi từng khối 100 ms (3200 byte). */
class MicCapture {
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var running = false

    @SuppressLint("MissingPermission") // quyền đã được xin trước khi gọi
    fun start(onChunk: (ByteArray) -> Unit) {
        stop()
        val rate = 16_000
        val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            rate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            maxOf(minBuf, 3200 * 4),
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            throw IllegalStateException("Không mở được micro")
        }
        record = rec
        running = true
        rec.startRecording()
        thread = Thread({
            val chunk = 3200
            while (running) {
                val buf = ByteArray(chunk)
                var off = 0
                while (running && off < chunk) {
                    val n = rec.read(buf, off, chunk - off)
                    if (n <= 0) break
                    off += n
                }
                if (off > 0) onChunk(if (off == chunk) buf else buf.copyOf(off))
            }
        }, "mic").also { it.start() }
    }

    fun stop() {
        running = false
        thread?.join(500)
        thread = null
        record?.let {
            try { it.stop() } catch (_: Exception) {}
            it.release()
        }
        record = null
    }
}
