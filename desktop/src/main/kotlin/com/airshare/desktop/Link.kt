package com.airshare.desktop

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.mux.airshare.astp.Crypto
import com.mux.airshare.astp.Protocol
import com.mux.airshare.astp.Session
import java.io.File
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.jmdns.JmDNS
import javax.jmdns.ServiceEvent
import javax.jmdns.ServiceInfo
import javax.jmdns.ServiceListener
import javax.swing.SwingUtilities
import kotlin.concurrent.thread

data class Device(val id: String, val name: String, val platform: String, val host: String, val port: Int)

class Question(val title: String, val detail: String) {
    private val latch = CountDownLatch(1)
    private var yes = false

    fun answer(value: Boolean) {
        yes = value
        latch.countDown()
    }

    fun await(): Boolean = latch.await(110, TimeUnit.SECONDS) && yes
}

/** ASTP over the local network (router or hotspot). Bluetooth is not implemented on desktop. */
object Link {
    private const val PORT = 47530
    private val home = File(System.getProperty("user.home"), ".airshare")
    private val saveDir = File(System.getProperty("user.home"), "Downloads/AirShare")
    private val identity = Crypto.Identity.loadOrCreate(File(home, "identity.key"))
    private val trustFile = File(home, "trusted.txt")
    private val myName = runCatching { java.net.InetAddress.getLocalHost().hostName }.getOrDefault("Computer")
    private val platform = System.getProperty("os.name").lowercase().let {
        if (it.startsWith("windows")) "windows" else if (it.startsWith("mac")) "macos" else "linux"
    }

    val devices = mutableStateListOf<Device>()
    var status by mutableStateOf("Starting...")
    var progress by mutableStateOf(0f)
    var busy by mutableStateOf(false)
    var question by mutableStateOf<Question?>(null)
    var addresses by mutableStateOf("")

    @Volatile
    private var session: Session? = null

    @Volatile
    private var cancelRequested = false

    private fun checkCancelled() {
        if (cancelRequested) throw java.io.IOException("Cancelled")
    }
    private var server: ServerSocket? = null
    private val mdns = ArrayList<JmDNS>()

    private fun ui(block: () -> Unit) = SwingUtilities.invokeLater(block)

    private fun localAddresses(): List<Inet4Address> = NetworkInterface.getNetworkInterfaces().toList()
        .filter { it.isUp && !it.isLoopback && !it.isVirtual }
        .flatMap { it.inetAddresses.toList() }
        .filterIsInstance<Inet4Address>()

    fun start() {
        thread(isDaemon = true) {
            try {
                val socket = runCatching { ServerSocket(PORT) }.getOrElse { ServerSocket(0) }
                server = socket
                val ips = localAddresses()
                ui {
                    addresses = ips.joinToString("  ") { "${it.hostAddress}:${socket.localPort}" }
                    status = "Ready. Keep this window open to receive."
                }
                for (ip in ips) runCatching { announce(ip, socket.localPort) }
                while (!socket.isClosed) incoming(socket.accept())
            } catch (e: Exception) {
                ui { status = "Cannot receive: ${e.message}" }
            }
        }
    }

    private fun announce(ip: Inet4Address, port: Int) {
        val dns = JmDNS.create(ip)
        mdns.add(dns)
        val type = "${Protocol.SERVICE_TYPE}.local."
        dns.addServiceListener(type, object : ServiceListener {
            override fun serviceAdded(event: ServiceEvent) = dns.requestServiceInfo(event.type, event.name)

            override fun serviceRemoved(event: ServiceEvent) {
                ui { devices.removeAll { event.name.endsWith(it.id.take(12)) } }
            }

            override fun serviceResolved(event: ServiceEvent) {
                val info = event.info
                val id = info.getPropertyString("id") ?: return
                val host = info.inet4Addresses.firstOrNull()?.hostAddress ?: return
                if (id == identity.id) return
                val device = Device(id, info.getPropertyString("name") ?: event.name,
                    info.getPropertyString("pf") ?: "unknown", host, info.port)
                ui {
                    devices.removeAll { it.id == id }
                    devices.add(device)
                }
            }
        })
        dns.registerService(
            ServiceInfo.create(type, "AirShare-${identity.id.take(12)}", port, 0, 0,
                mapOf("id" to identity.id, "name" to myName.take(40), "pf" to platform, "v" to "1"))
        )
    }

    private fun trusted(id: String) = trustFile.exists() && id in trustFile.readLines()

    private fun trust(id: String) {
        if (!trusted(id)) trustFile.appendText("$id\n")
    }

    private fun ask(q: Question): Boolean {
        ui { question = q }
        val result = q.await()
        ui { if (question === q) question = null }
        return result
    }

    private fun incoming(socket: Socket) {
        if (busy) {
            socket.close()
            return
        }
        busy = true
        val s = Session(socket, identity, myName, platform)
        session = s
        run("Received into ${saveDir.absolutePath}") {
            var text = ""
            s.receive(File(home, "partial"), object : Session.ReceiveListener {
                override fun approve(peer: Session.Peer, offer: Protocol.Offer): Boolean {
                    val known = if (trusted(peer.id)) "Paired device" else "NEW device: check both screens show the same code"
                    val list = offer.files.take(5).joinToString("\n") { it.path }
                    val ok = ask(Question("Accept from ${peer.name}?",
                        "Code ${peer.code}\n$known\n${offer.files.size} files, ${offer.totalSize() / 1024} KB\n$list"))
                    if (ok) {
                        trust(peer.id)
                        text = offer.text
                    }
                    return ok
                }

                override fun received(verified: File, meta: Protocol.FileMeta) {
                    val root = saveDir.canonicalFile
                    var target = File(root, meta.path).canonicalFile
                    require(target.path.startsWith(root.path + File.separator)) { "unsafe path" }
                    target.parentFile.mkdirs()
                    val base = target.nameWithoutExtension
                    val ext = if (target.extension.isEmpty()) "" else ".${target.extension}"
                    var n = 1
                    while (target.exists()) target = File(target.parentFile, "$base (${n++})$ext")
                    if (!verified.renameTo(target)) verified.copyTo(target)
                }

                override fun update(done: Long, total: Long) = report(done, total)
            })
            if (text.isNotEmpty()) ui { question = Question("Text received", text) }
        }
    }

    fun send(host: String, port: Int, picked: List<File>, text: String, expectedId: String? = null) {
        if (busy) return
        if (picked.isEmpty() && text.isBlank()) {
            status = "Choose files or type a text first"
            return
        }
        busy = true
        cancelRequested = false
        session = null
        status = "Preparing..."
        var current: Session? = null
        run("Sent") {
            val used = HashSet<String>()
            val files = picked.flatMap { root ->
                val base = root.absoluteFile.parentFile
                root.walkTopDown().filter { it.isFile }.map { file ->
                    checkCancelled()
                    val original = file.absoluteFile.relativeTo(base).invariantSeparatorsPath
                        .split('/').joinToString("/") { Protocol.safeName(it) }
                    var path = original
                    var copy = 1
                    while (!used.add(path.lowercase())) {
                        val cut = original.lastIndexOf('/') + 1
                        path = original.substring(0, cut) + "${copy++}_" + original.substring(cut)
                    }
                    Session.SendFile(
                        Protocol.FileMeta(path, file.length(), "application/octet-stream",
                            Crypto.sha256Hex(file.inputStream()))
                    ) { file.inputStream() }
                }.toList()
            }
            checkCancelled()
            val socket = Socket()
            socket.connect(InetSocketAddress(host, port), 10_000)
            current = Session(socket, identity, myName, platform)
            session = current
            checkCancelled()
            ui { status = "Waiting for the receiver..." }
            current!!.send(files, text, object : Session.SendListener {
                override fun confirmPeer(peer: Session.Peer): Boolean {
                    val mismatch = expectedId?.length == 32 && expectedId != peer.id
                    if (!mismatch && trusted(peer.id)) return true
                    val ok = ask(Question(if (mismatch) "Different device answered: ${peer.name}" else "Pair with ${peer.name}?", "Continue only if the other screen shows ${peer.code}"))
                    if (ok) trust(peer.id)
                    return ok
                }

                override fun update(done: Long, total: Long) = report(done, total)
            })
        }
    }

    private var lastReport = 0L

    private fun report(done: Long, total: Long) {
        val now = System.currentTimeMillis()
        if (done < total && now - lastReport < 200) return
        lastReport = now
        ui {
            progress = if (total > 0) done.toFloat() / total else 1f
            status = "Transferring ${done / 1024} / ${total / 1024} KB"
        }
    }

    private fun run(success: String, block: () -> Unit) {
        progress = 0f
        thread(isDaemon = true) {
            val result = runCatching(block).fold({ success }, { it.message ?: "Failed" })
            ui {
                status = result
                busy = false
                question = question?.takeIf { it.title == "Text received" }
            }
        }
    }

    fun cancel() {
        cancelRequested = true
        session?.cancel()
        question?.answer(false)
    }

    fun stop() {
        server?.close()
        mdns.forEach { runCatching { it.close() } }
    }
}
