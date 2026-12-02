package com.quan.dichdamthoai.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuAnchorType
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import com.quan.dichdamthoai.AppSettings
import com.quan.dichdamthoai.ConversationViewModel
import com.quan.dichdamthoai.Lang
import uniffi.dichcore.SessionStatus
import uniffi.dichcore.SessionSummary
import uniffi.dichcore.TurnView
import uniffi.dichcore.deleteSession
import uniffi.dichcore.exportSessionText
import uniffi.dichcore.listSessions
import uniffi.dichcore.loadSession
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private sealed class Screen {
    data object Main : Screen()
    data object Settings : Screen()
    data object History : Screen()
    data class Detail(val summary: SessionSummary) : Screen()
}

@Composable
fun AppRoot(settings: AppSettings) {
    val vm: ConversationViewModel = viewModel()
    var screen by remember { mutableStateOf<Screen>(if (settings.hasKeyForEngine) Screen.Main else Screen.Settings) }

    BackHandler(enabled = screen != Screen.Main) {
        screen = when (val s = screen) {
            is Screen.Detail -> Screen.History
            else -> Screen.Main
        }
    }

    when (val s = screen) {
        Screen.Main -> MainScreen(vm, settings, onSettings = { screen = Screen.Settings }, onHistory = { screen = Screen.History })
        Screen.Settings -> SettingsScreen(settings, onBack = { if (settings.langA != settings.langB) screen = Screen.Main })
        Screen.History -> HistoryScreen(settings, onBack = { screen = Screen.Main }, onOpen = { screen = Screen.Detail(it) })
        is Screen.Detail -> DetailScreen(settings, s.summary, onBack = { screen = Screen.History })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MainScreen(vm: ConversationViewModel, settings: AppSettings, onSettings: () -> Unit, onHistory: () -> Unit) {
    val context = LocalContext.current
    val view = LocalView.current
    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) vm.toggle(settings) else vm.errorMessage = "App chưa được cấp quyền micro. Vào Cài đặt điện thoại → Ứng dụng → Dịch Đàm Thoại → Quyền → Micro."
    }
    // Giữ màn hình sáng khi đang dịch.
    DisposableEffect(vm.isActive) {
        view.keepScreenOn = vm.isActive
        onDispose { view.keepScreenOn = false }
    }

    val visible = vm.turns.filter { !it.empty }
    val listState = rememberLazyListState()
    LaunchedEffect(vm.turns.toList()) {
        if (visible.isNotEmpty()) listState.animateScrollToItem(visible.size - 1)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Dịch Đàm Thoại", fontSize = 18.sp) },
                navigationIcon = {
                    IconButton(onClick = onHistory, enabled = !vm.isActive) {
                        Icon(Icons.AutoMirrored.Filled.List, contentDescription = "Lịch sử")
                    }
                },
                actions = {
                    IconButton(onClick = { vm.newConversation() }, enabled = !vm.isActive && vm.turns.isNotEmpty()) {
                        Icon(Icons.Filled.Add, contentDescription = "Hội thoại mới")
                    }
                    IconButton(onClick = onSettings, enabled = !vm.isActive) {
                        Icon(Icons.Filled.Settings, contentDescription = "Cài đặt")
                    }
                },
            )
        },
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("👤 ${Lang.name(settings.langA)}", color = Color(0xFF2563EB), fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.weight(1f))
                Text("⇄", color = Color.Gray)
                Spacer(Modifier.weight(1f))
                Text("${Lang.name(settings.langB)} 👤", color = Color(0xFF16A34A), fontWeight = FontWeight.SemiBold)
            }
            HorizontalDivider()
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = androidx.compose.foundation.layout.PaddingValues(12.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (visible.isEmpty()) {
                    item {
                        Text(
                            "Bấm nút micro rồi cứ nói tự nhiên.\nApp tự nhận ra ${Lang.name(settings.langA)} hay ${Lang.name(settings.langB)} " +
                                "và dịch sang tiếng còn lại — không cần đổi chiều.",
                            color = Color.Gray, textAlign = TextAlign.Center,
                            modifier = Modifier.fillMaxWidth().padding(top = 80.dp),
                        )
                    }
                }
                items(visible, key = { it.id.toLong() }) { TurnBubble(it, settings) }
            }
            Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth()) {
                Column(
                    Modifier.fillMaxWidth().padding(vertical = 12.dp).navigationBarsPadding(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    val busy = vm.status == SessionStatus.STOPPING || vm.status == SessionStatus.CONNECTING
                    Button(
                        onClick = {
                            if (vm.isActive) vm.stop()
                            else if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) vm.toggle(settings)
                            else permLauncher.launch(Manifest.permission.RECORD_AUDIO)
                        },
                        enabled = !busy,
                        shape = CircleShape,
                        modifier = Modifier.size(76.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = if (vm.isActive) Color(0xFFDC2626) else MaterialTheme.colorScheme.primary),
                    ) {
                        Text(if (vm.isActive) "■" else "🎤", fontSize = 28.sp)
                    }
                    Spacer(Modifier.height(6.dp))
                    Text(
                        when (vm.status) {
                            SessionStatus.IDLE -> if (vm.turns.isEmpty()) "Bấm để bắt đầu" else "Bấm để nói tiếp"
                            SessionStatus.CONNECTING -> "Đang kết nối…"
                            SessionStatus.LISTENING -> "Đang nghe — " + if (settings.engineRaw == "qwen") "Qwen" else "Soniox"
                            SessionStatus.RECONNECTING -> "Mất mạng, đang kết nối lại…"
                            SessionStatus.STOPPING -> "Đang chốt câu cuối…"
                        },
                        fontSize = 13.sp, color = Color.Gray,
                    )
                }
            }
        }
    }

    vm.errorMessage?.let { msg ->
        AlertDialog(
            onDismissRequest = { vm.errorMessage = null },
            confirmButton = { TextButton(onClick = { vm.errorMessage = null }) { Text("OK") } },
            title = { Text("Thông báo") },
            text = { Text(msg) },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LangPicker(label: String, value: String, onChange: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    ExposedDropdownMenuBox(expanded = open, onExpandedChange = { open = it }) {
        OutlinedTextField(
            value = "${Lang.flag(value)} ${Lang.name(value)}",
            onValueChange = {},
            readOnly = true,
            label = { Text(label) },
            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(open) },
            modifier = Modifier.menuAnchor(MenuAnchorType.PrimaryNotEditable).fillMaxWidth(),
        )
        ExposedDropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            Lang.all.forEach { l ->
                DropdownMenuItem(text = { Text("${Lang.flag(l.code)} ${l.name}") }, onClick = { onChange(l.code); open = false })
            }
        }
    }
}

@Composable
private fun SectionTitle(t: String) {
    Text(t, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(top = 12.dp))
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SettingsScreen(s: AppSettings, onBack: () -> Unit) {
    val context = LocalContext.current
    fun open(url: String) = context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Cài đặt") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Quay lại") } },
            )
        },
    ) { pad ->
        Column(
            Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            SectionTitle("Cặp ngôn ngữ")
            LangPicker("Người A nói", s.langA) { s.langA = it }
            LangPicker("Người B nói", s.langB) { s.langB = it }
            if (s.langA == s.langB) Text("Hai ngôn ngữ phải khác nhau", color = Color.Red)
            OutlinedButton(onClick = { val a = s.langA; s.langA = s.langB; s.langB = a }) { Text("⇄  Đổi chỗ A và B") }

            SectionTitle("Dịch vụ nhận dạng + dịch")
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                listOf("soniox" to "Soniox", "qwen" to "Qwen").forEachIndexed { i, (k, label) ->
                    SegmentedButton(
                        selected = s.engineRaw == k,
                        onClick = { s.engineRaw = k },
                        shape = SegmentedButtonDefaults.itemShape(i, 2),
                    ) { Text(label) }
                }
            }
            Text(
                if (s.engineRaw == "qwen") "Qwen: qwen3-asr-flash-realtime nhận dạng + tự nhận diện ngôn ngữ, sau đó model chat dịch từng câu."
                else "Soniox stt-rt-v5, chế độ dịch 2 chiều có sẵn: nhanh, rẻ (~0,12 USD/giờ).",
                fontSize = 13.sp, color = Color.Gray,
            )

            if (s.engineRaw == "soniox") {
                SectionTitle("API key Soniox")
                OutlinedTextField(
                    value = s.sonioxKey, onValueChange = { s.sonioxKey = it },
                    label = { Text("Dán API key Soniox") }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth(),
                )
                TextButton(onClick = { open("https://console.soniox.com") }) { Text("Lấy key tại console.soniox.com") }
            } else {
                SectionTitle("API key Qwen (DashScope)")
                OutlinedTextField(
                    value = s.qwenKey, onValueChange = { s.qwenKey = it },
                    label = { Text("Dán API key (sk-…)") }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth(),
                )
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                    listOf("intl" to "Quốc tế (Singapore)", "cn" to "Trung Quốc").forEachIndexed { i, (k, label) ->
                        SegmentedButton(
                            selected = s.qwenRegionRaw == k,
                            onClick = { s.qwenRegionRaw = k },
                            shape = SegmentedButtonDefaults.itemShape(i, 2),
                        ) { Text(label, fontSize = 13.sp) }
                    }
                }
                OutlinedTextField(
                    value = s.qwenModel, onValueChange = { s.qwenModel = it.trim() },
                    label = { Text("Model dịch") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                )
                Text("Key phải cùng khu vực đã chọn. Nếu model báo không tồn tại, đổi thành \"qwen-plus\".", fontSize = 13.sp, color = Color.Gray)
                TextButton(onClick = { open("https://modelstudio.console.alibabacloud.com") }) { Text("Lấy key tại Model Studio") }
            }

            SectionTitle("Hiển thị tiếng Nhật")
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Furigana trên chữ Kanji", Modifier.weight(1f))
                Switch(checked = s.showFurigana, onCheckedChange = { s.showFurigana = it })
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Thêm dòng Hiragana đầy đủ", Modifier.weight(1f))
                Switch(checked = s.showHiraganaLine, onCheckedChange = { s.showHiraganaLine = it })
            }
            Text("Cỡ chữ: ${(s.textScale * 100).toInt()}%")
            Slider(value = s.textScale, onValueChange = { s.textScale = it }, valueRange = 0.8f..1.8f, steps = 9)

            Text(
                "Key được mã hoá trên máy. Âm thanh gửi thẳng tới dịch vụ bạn chọn, không qua máy chủ trung gian. Lịch sử chỉ lưu trên máy.",
                fontSize = 12.sp, color = Color.Gray,
            )
            Button(onClick = onBack, enabled = s.langA != s.langB, modifier = Modifier.fillMaxWidth()) { Text("Xong") }
        }
    }
}

private fun dateText(ms: ULong): String =
    SimpleDateFormat("dd/MM/yyyy HH:mm", Locale.getDefault()).format(Date(ms.toLong()))

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HistoryScreen(settings: AppSettings, onBack: () -> Unit, onOpen: (SessionSummary) -> Unit) {
    val sessions = remember { mutableStateListOf<SessionSummary>().apply { addAll(listSessions(settings.historyDir)) } }
    var confirmDelete by remember { mutableStateOf<SessionSummary?>(null) }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Lịch sử") },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Quay lại") } },
            )
        },
    ) { pad ->
        LazyColumn(Modifier.padding(pad).fillMaxSize()) {
            if (sessions.isEmpty()) item { Text("Chưa có cuộc hội thoại nào.", color = Color.Gray, modifier = Modifier.padding(16.dp)) }
            items(sessions, key = { it.id }) { s ->
                Row(
                    Modifier.fillMaxWidth().clickable { onOpen(s) }.padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(s.preview.ifEmpty { "(trống)" }, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Text(
                            "${Lang.flag(s.langA)}⇄${Lang.flag(s.langB)}  ${dateText(s.startedMs)} · ${s.turnCount} câu · ${s.engine}",
                            fontSize = 12.sp, color = Color.Gray,
                        )
                    }
                    IconButton(onClick = { confirmDelete = s }) { Icon(Icons.Filled.Delete, "Xoá") }
                }
                HorizontalDivider()
            }
        }
    }
    confirmDelete?.let { s ->
        AlertDialog(
            onDismissRequest = { confirmDelete = null },
            title = { Text("Xoá cuộc hội thoại?") },
            text = { Text("Không thể khôi phục sau khi xoá.") },
            confirmButton = {
                TextButton(onClick = {
                    try { deleteSession(settings.historyDir, s.id) } catch (_: Exception) {}
                    sessions.remove(s)
                    confirmDelete = null
                }) { Text("Xoá", color = Color.Red) }
            },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Huỷ") } },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DetailScreen(settings: AppSettings, summary: SessionSummary, onBack: () -> Unit) {
    val context = LocalContext.current
    val turns: List<TurnView> = remember(summary.id) {
        try { loadSession(settings.historyDir, summary.id).turns.filter { !it.empty } } catch (_: Exception) { emptyList() }
    }
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(dateText(summary.startedMs), fontSize = 16.sp) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Quay lại") } },
                actions = {
                    IconButton(onClick = {
                        val text = try { exportSessionText(settings.historyDir, summary.id) } catch (_: Exception) { "" }
                        if (text.isNotEmpty()) {
                            val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text) }
                            context.startActivity(Intent.createChooser(send, "Chia sẻ hội thoại"))
                        }
                    }) { Icon(Icons.Filled.Share, "Chia sẻ") }
                },
            )
        },
    ) { pad ->
        LazyColumn(
            Modifier.padding(pad).fillMaxSize(),
            contentPadding = androidx.compose.foundation.layout.PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            items(turns, key = { it.id.toLong() }) { TurnBubble(it, settings) }
        }
    }
}
