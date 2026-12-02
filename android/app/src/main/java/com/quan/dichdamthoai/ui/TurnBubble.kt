package com.quan.dichdamthoai.ui

import androidx.compose.foundation.border
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.quan.dichdamthoai.AppSettings
import com.quan.dichdamthoai.Lang
import uniffi.dichcore.RubySegment
import uniffi.dichcore.Side
import uniffi.dichcore.TurnView

private val Blue = Color(0xFF2563EB)
private val Green = Color(0xFF16A34A)
private val Gray = Color(0xFF6B7280)

/** Một lượt nói: câu gốc (nhỏ) + bản dịch (to). Người A bên trái, người B bên phải. */
@Composable
fun TurnBubble(turn: TurnView, settings: AppSettings) {
    val tint = when (turn.side) {
        Side.A -> Blue
        Side.B -> Green
        Side.OTHER -> Gray
    }
    val base = 16f * settings.textScale
    Box(
        Modifier.fillMaxWidth(),
        contentAlignment = if (turn.side == Side.B) Alignment.CenterEnd else Alignment.CenterStart,
    ) {
        Column(
            Modifier
                .fillMaxWidth(0.88f)
                .background(tint.copy(alpha = 0.10f), RoundedCornerShape(16.dp))
                .border(1.dp, tint.copy(alpha = if (turn.closed) 0.25f else 0.6f), RoundedCornerShape(16.dp))
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            val label = buildString {
                append("${Lang.flag(turn.lang)} ${Lang.name(turn.lang)}")
                if (turn.targetLang.isNotEmpty()) append("  →  ${Lang.flag(turn.targetLang)} ${Lang.name(turn.targetLang)}")
            }
            Text(label, color = tint, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)

            TextBlock(
                lang = turn.lang, final = turn.original, partial = turn.originalPartial,
                ruby = turn.originalRuby, partialRuby = turn.originalPartialRuby, hiragana = turn.originalHiragana,
                size = base, weight = FontWeight.Normal, color = Gray, settings = settings,
            )
            if (turn.translation.isNotEmpty() || turn.translationPartial.isNotEmpty()) {
                HorizontalDivider(color = tint.copy(alpha = 0.3f))
                TextBlock(
                    lang = turn.targetLang, final = turn.translation, partial = turn.translationPartial,
                    ruby = turn.translationRuby, partialRuby = turn.translationPartialRuby, hiragana = turn.translationHiragana,
                    size = base * 1.3f, weight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface, settings = settings,
                )
            }
        }
    }
}

@Composable
private fun TextBlock(
    lang: String, final: String, partial: String,
    ruby: List<RubySegment>, partialRuby: List<RubySegment>, hiragana: String,
    size: Float, weight: FontWeight, color: Color, settings: AppSettings,
) {
    if (lang == "ja") {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            RubyText(ruby, partialRuby, size, weight, color, settings.showFurigana)
            if (settings.showHiraganaLine && hiragana.isNotEmpty()) {
                Text(hiragana, fontSize = (size * 0.75f).sp, color = Gray)
            }
        }
    } else {
        Text(
            buildAnnotatedString {
                withStyle(SpanStyle(color = color)) { append(final) }
                withStyle(SpanStyle(color = Gray.copy(alpha = 0.7f))) { append(partial) }
            },
            fontSize = size.sp,
            fontWeight = weight,
        )
    }
}

private data class RubyUnit(val surface: String, val reading: String?, val partial: Boolean)

/** Tiếng Nhật kèm furigana: mỗi ô = hiragana nhỏ phía trên + chữ chính phía dưới. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RubyText(
    final: List<RubySegment>, partial: List<RubySegment>,
    size: Float, weight: FontWeight, color: Color, showReading: Boolean,
) {
    val units = buildList {
        fun addSegs(segs: List<RubySegment>, isPartial: Boolean) {
            for (seg in segs) {
                val r = seg.reading
                if (r != null) {
                    add(RubyUnit(seg.surface, r, isPartial)); continue
                }
                // Đoạn không furigana: tách từng ký tự (từ Latin giữ nguyên) để xuống dòng đẹp.
                val word = StringBuilder()
                var i = 0
                while (i < seg.surface.length) {
                    val cp = seg.surface.codePointAt(i)
                    val ch = String(Character.toChars(cp))
                    if (cp < 128 && !Character.isWhitespace(cp)) {
                        word.append(ch)
                    } else {
                        if (word.isNotEmpty()) { add(RubyUnit(word.toString(), null, isPartial)); word.clear() }
                        add(RubyUnit(ch, null, isPartial))
                    }
                    i += Character.charCount(cp)
                }
                if (word.isNotEmpty()) add(RubyUnit(word.toString(), null, isPartial))
            }
        }
        addSegs(final, false)
        addSegs(partial, true)
    }
    FlowRow {
        for (u in units) {
            val c = if (u.partial) Gray.copy(alpha = 0.7f) else color
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                if (showReading) {
                    Text(
                        u.reading ?: " ",
                        fontSize = (size * 0.5f).sp,
                        color = c.copy(alpha = 0.8f),
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.height((size * 0.8f).dp).alpha(if (u.reading == null) 0f else 1f),
                    )
                }
                Text(u.surface, fontSize = size.sp, fontWeight = weight, color = c, maxLines = 1, softWrap = false)
            }
        }
    }
}
