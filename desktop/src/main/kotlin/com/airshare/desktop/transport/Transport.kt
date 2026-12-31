package com.airshare.desktop.transport

import java.net.InetAddress

data class PeerDevice(
    val id: String,
    val displayName: String,
    val address: InetAddress,
    val port: Int
)

enum class TransportKind {
    WIFI_DIRECT,
    HOTSPOT,
    LOCAL_NETWORK
}

interface PeerDiscovery : AutoCloseable {
    fun start(onPeerFound: (PeerDevice) -> Unit)
    fun stop()
}

interface PeerTransport : AutoCloseable {
    val kind: TransportKind
    suspend fun send(peer: PeerDevice, files: List<java.io.File>, onProgress: (Long, Long) -> Unit)
}
