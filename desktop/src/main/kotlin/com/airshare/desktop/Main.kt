package com.airshare.desktop

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application

fun main() = application {
    Window(onCloseRequest = ::exitApplication, title = "Air Share Desktop") {
        MaterialTheme {
            Surface(modifier = Modifier.fillMaxSize()) {
                DesktopHome()
            }
        }
    }
}

@Composable
private fun DesktopHome() {
    var status by remember { mutableStateOf("Ready. Choose a file to prepare a transfer.") }
    var discovery by remember { mutableStateOf(false) }

    Column(
        modifier = Modifier.fillMaxSize().padding(28.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text("AIR SHARE", style = MaterialTheme.typography.headlineLarge)
        Text("Offline peer-to-peer sharing", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(8.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(onClick = {
                discovery = !discovery
                status = if (discovery) {
                    "LAN/hotspot discovery preview enabled. Bluetooth and Wi-Fi Direct adapters are not connected yet."
                } else "Discovery stopped."
            }) {
                Text(if (discovery) "Stop discovery" else "Find nearby devices")
            }
            Button(onClick = { status = "File picker and sending flow are the next implementation step." }) {
                Text("Send files")
            }
        }
        Text(status, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(12.dp))
        Text("Transport roadmap", style = MaterialTheme.typography.titleMedium)
        Text("1. Bluetooth discovery adapter")
        Text("2. Wi-Fi Direct / Wi-Fi P2P bulk transport")
        Text("3. Temporary hotspot fallback")
        Text("4. Optional existing-LAN fallback")
        Text("This desktop foundation does not claim that native Bluetooth or Wi-Fi Direct is implemented.")
    }
}
