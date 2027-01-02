package com.mux.android.airshare.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.mux.android.airshare.data.Link

/** Full-screen page for iPhone and computer transfers over a shared hotspot or Wi-Fi network. */
@Composable
fun LinkScreen(onClose: () -> Unit) {
    val ctx = LocalContext.current
    val c = Hud.colors
    var address by remember { mutableStateOf("") }
    DisposableEffect(Unit) {
        Link.open(ctx)
        onDispose { Link.close(ctx) }
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Overlay("IPHONE / PC", onClose) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                HudPanel(Modifier.fillMaxWidth(), "BOTH DEVICES ON ONE HOTSPOT / WI-FI") {
                    HudText("This phone:\n${Link.addresses}", color = c.text, size = 12.sp)
                    HudText("To send, first choose files or text on the SEND tab. Keep this page open to receive.", color = c.dim, size = 10.sp)
                    if (Link.status.isNotEmpty()) HudText(Link.status, color = c.accent, size = 12.sp)
                    if (Link.busy) {
                        HudButton("CANCEL", Modifier.fillMaxWidth().height(44.dp), KeyKind.DANGER, fontSize = 12.sp) { Link.cancel() }
                    }
                }
                Spacer(Modifier.height(8.dp))
                HudPanel(Modifier.fillMaxWidth(), "TAP TO SEND") {
                    if (Link.devices.isEmpty()) HudText("SEARCHING...", color = c.dim, size = 11.sp)
                    for (d in Link.devices) {
                        HudItem(Modifier.fillMaxWidth(), onClick = { Link.send(ctx, d.host, d.port, d.id) }) {
                            HudText("${d.name} (${d.platform})", color = c.text, size = 13.sp)
                        }
                    }
                    Spacer(Modifier.height(8.dp))
                    HudField(address, "192.168.43.20:47530", Modifier.fillMaxWidth().height(44.dp)) { address = it }
                    HudButton("SEND TO ADDRESS", Modifier.fillMaxWidth().height(44.dp), KeyKind.ACCENT, enabled = !Link.busy && address.isNotBlank(), fontSize = 12.sp) {
                        val port = address.substringAfter(':', "47530").trim().toIntOrNull() ?: 47530
                        if (port in 1..65535) Link.send(ctx, address.substringBefore(':').trim(), port)
                    }
                }
            }
        }
        Link.question?.let { q ->
            HudDialog(q.title, onDismiss = {}) {
                HudText(q.detail, color = c.text, size = 12.sp)
                DialogButtons(
                    Triple("REJECT", KeyKind.DANGER) { q.answer(false) },
                    Triple("ACCEPT", KeyKind.GOOD) { q.answer(true) }
                )
            }
        }
    }
}
