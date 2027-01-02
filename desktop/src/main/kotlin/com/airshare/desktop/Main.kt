package com.airshare.desktop

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import java.io.File
import javax.swing.JFileChooser

fun main() {
    Link.start()
    application {
        Window(onCloseRequest = { Link.stop(); exitApplication() }, title = "Air Share Desktop") {
            MaterialTheme(colorScheme = darkColorScheme()) {
                Surface(modifier = Modifier.fillMaxSize()) {
                    DesktopHome()
                }
            }
        }
    }
}

private fun chooseFiles(): List<File> {
    val chooser = JFileChooser().apply {
        isMultiSelectionEnabled = true
        fileSelectionMode = JFileChooser.FILES_AND_DIRECTORIES
    }
    return if (chooser.showOpenDialog(null) == JFileChooser.APPROVE_OPTION) chooser.selectedFiles.toList() else emptyList()
}

@Composable
private fun DesktopHome() {
    var picked by remember { mutableStateOf(emptyList<File>()) }
    var text by remember { mutableStateOf("") }
    var address by remember { mutableStateOf("") }

    Column(
        modifier = Modifier.fillMaxSize().padding(28.dp).verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text("AIR SHARE", style = MaterialTheme.typography.headlineLarge)
        Text("Offline sharing over a shared hotspot or local network. No internet needed.")
        Text("This computer: ${Link.addresses}")
        Text(Link.status)
        if (Link.busy) {
            LinearProgressIndicator(progress = { Link.progress }, modifier = Modifier.fillMaxWidth())
            Button(onClick = { Link.cancel() }) { Text("Cancel") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(onClick = { picked = picked + chooseFiles() }) { Text("Add files or folders") }
            OutlinedButton(onClick = { picked = emptyList() }) { Text("Clear") }
        }
        picked.forEach { Text(it.name) }
        OutlinedTextField(text, { text = it }, label = { Text("Text message (optional)") }, modifier = Modifier.fillMaxWidth())
        Text("Nearby devices", style = MaterialTheme.typography.titleMedium)
        if (Link.devices.isEmpty()) Text("Searching... If a device is not listed, type its address below.")
        Link.devices.forEach { d ->
            Button(enabled = !Link.busy, onClick = { Link.send(d.host, d.port, picked, text, d.id) }) {
                Text("Send to ${d.name} (${d.platform})")
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(address, { address = it }, label = { Text("Address, e.g. 192.168.43.20:47530") })
            Button(enabled = !Link.busy && address.isNotBlank(), onClick = {
                val host = address.substringBefore(':').trim()
                val port = address.substringAfter(':', "47530").trim().toIntOrNull() ?: 47530
                if (port in 1..65535) Link.send(host, port, picked, text)
            }) { Text("Send") }
        }
    }

    Link.question?.let { q ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(q.title) },
            text = { Text(q.detail) },
            confirmButton = { Button(onClick = { q.answer(true); Link.question = null }) { Text("OK / Accept") } },
            dismissButton = { OutlinedButton(onClick = { q.answer(false); Link.question = null }) { Text("Reject / Close") } }
        )
    }
}
