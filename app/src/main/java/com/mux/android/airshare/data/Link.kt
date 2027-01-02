package com.mux.android.airshare.data

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.mux.airshare.astp.Crypto
import com.mux.airshare.astp.Protocol
import com.mux.airshare.astp.Session
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.net.Inet4Address
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class LinkDevice(val id: String, val name: String, val platform: String, val host: String, val port: Int)

class LinkQuestion(val title: String, val detail: String) {
    private val latch = CountDownLatch(1)
    private var yes = false

    fun answer(value: Boolean) {
        yes = value
        Link.question = null
        latch.countDown()
    }

    fun await(): Boolean = latch.await(110, TimeUnit.SECONDS) && yes
}

/**
 * Transfers with iPhone and desktop over a shared hotspot / LAN (ASTP, see docs/TRANSFER_PROTOCOL.md).
 * Separate from the Nearby Connections path in [Air], which stays the Android to Android transport.
 */
object Link {
    private const val TYPE = Protocol.SERVICE_TYPE
    private const val PORT = 47530
    private val main = Handler(Looper.getMainLooper())

    val devices = mutableStateListOf<LinkDevice>()
    var status by mutableStateOf("")
    var addresses by mutableStateOf("")
    var busy by mutableStateOf(false)
    var question by mutableStateOf<LinkQuestion?>(null)

    private var server: ServerSocket? = null
    private var registration: NsdManager.RegistrationListener? = null
    private var discovery: NsdManager.DiscoveryListener? = null
    private var resolving = false

    /** Only receive while the page that can show the ACCEPT / REJECT question is on screen. */
    @Volatile
    private var pageOpen = false

    @Volatile
    private var session: Session? = null

    @Volatile
    private var cancelRequested = false

    private fun checkCancelled() {
        if (cancelRequested) throw java.io.IOException("Cancelled")
    }
    private var lastReport = 0L

    private fun identity(app: Context) = Crypto.Identity.loadOrCreate(File(app.noBackupFilesDir, "astp-identity.key"))

    private fun trusted(app: Context, id: String) =
        app.getSharedPreferences("astp_trusted", Context.MODE_PRIVATE).contains(id)

    private fun trust(app: Context, id: String) {
        app.getSharedPreferences("astp_trusted", Context.MODE_PRIVATE).edit().putBoolean(id, true).apply()
    }

    fun open(ctx: Context) {
        pageOpen = true
        if (server != null) return
        val app = ctx.applicationContext
        try {
            val socket = try {
                ServerSocket(PORT)
            } catch (e: IOException) {
                ServerSocket(0)
            }
            server = socket
            addresses = NetworkInterface.getNetworkInterfaces().toList()
                .filter { it.isUp && !it.isLoopback }
                .flatMap { it.inetAddresses.toList() }
                .filterIsInstance<Inet4Address>()
                .joinToString("\n") { "${it.hostAddress}:${socket.localPort}" }
            thread(isDaemon = true) {
                while (!socket.isClosed) {
                    val client = try {
                        socket.accept()
                    } catch (e: IOException) {
                        break
                    }
                    incoming(app, client)
                }
            }
            advertise(app, socket.localPort)
            browse(app)
        } catch (e: Exception) {
            status = "CANNOT START: ${e.message}"
        }
    }

    fun close(ctx: Context) {
        pageOpen = false
        if (busy) return
        val nsd = ctx.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager
        registration?.let { runCatching { nsd.unregisterService(it) } }
        discovery?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        registration = null
        discovery = null
        runCatching { server?.close() }
        server = null
        devices.clear()
    }

    private fun advertise(app: Context, port: Int) {
        val id = identity(app).id
        val info = NsdServiceInfo().apply {
            serviceName = "AirShare-${id.take(12)}"
            serviceType = TYPE
            setPort(port)
            setAttribute("id", id)
            setAttribute("name", AppSettings.myName())
            setAttribute("pf", "android")
            setAttribute("v", "1")
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(s: NsdServiceInfo) {}
            override fun onRegistrationFailed(s: NsdServiceInfo, error: Int) {}
            override fun onServiceUnregistered(s: NsdServiceInfo) {}
            override fun onUnregistrationFailed(s: NsdServiceInfo, error: Int) {}
        }
        registration = listener
        (app.getSystemService(Context.NSD_SERVICE) as NsdManager).registerService(info, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    private fun browse(app: Context) {
        val nsd = app.getSystemService(Context.NSD_SERVICE) as NsdManager
        val myName = "AirShare-${identity(app).id.take(12)}"
        val pending = ArrayDeque<NsdServiceInfo>()

        // NsdManager can only resolve one service at a time.
        fun resolveNext() {
            if (resolving) return
            val next = pending.removeFirstOrNull() ?: return
            resolving = true
            nsd.resolveService(next, object : NsdManager.ResolveListener {
                override fun onResolveFailed(s: NsdServiceInfo, error: Int) {
                    main.post { resolving = false; resolveNext() }
                }

                override fun onServiceResolved(s: NsdServiceInfo) {
                    fun attr(key: String) = s.attributes[key]?.toString(Charsets.UTF_8)
                    val host = s.host?.hostAddress
                    main.post {
                        if (host != null) {
                            val id = attr("id") ?: s.serviceName
                            devices.removeAll { it.id == id }
                            devices.add(LinkDevice(id, attr("name") ?: s.serviceName, attr("pf") ?: "unknown", host, s.port))
                        }
                        resolving = false
                        resolveNext()
                    }
                }
            })
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, error: Int) {
                main.post { status = "SEARCH FAILED ($error) - TYPE THE ADDRESS INSTEAD" }
            }

            override fun onStopDiscoveryFailed(type: String, error: Int) {}
            override fun onServiceFound(s: NsdServiceInfo) {
                if (s.serviceName != myName) main.post { pending.addLast(s); resolveNext() }
            }

            override fun onServiceLost(s: NsdServiceInfo) {
                main.post { devices.removeAll { s.serviceName.endsWith(it.id.take(12)) } }
            }
        }
        resolving = false
        discovery = listener
        nsd.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    private fun ask(q: LinkQuestion): Boolean {
        main.post { question = q }
        val result = q.await()
        main.post { if (question === q) question = null }
        return result
    }

    private fun report(done: Long, total: Long) {
        val now = System.currentTimeMillis()
        if (done < total && now - lastReport < 300) return
        lastReport = now
        main.post { status = "${Files.fmt(done)} / ${Files.fmt(total)}" }
    }

    private fun record(peer: String, outgoing: Boolean, names: List<String>, bytes: Long, result: String, uris: List<String>, mimes: List<String>, text: String) {
        main.post {
            HistoryStore.add(
                HistItem(System.currentTimeMillis(), peer, outgoing, names.take(3).joinToString(", ").ifEmpty { "TEXT MESSAGE" },
                    names.size, bytes, result, uris, mimes, text)
            )
        }
    }

    private fun incoming(app: Context, socket: Socket) {
        if (!pageOpen || !AppSettings.visible || busy || Air.busy()) {
            socket.close()
            return
        }
        busy = true
        val s = Session(socket, identity(app), AppSettings.myName(), "android")
        session = s
        thread(isDaemon = true) {
            var peerName = ""
            var offer: Protocol.Offer? = null
            val uris = ArrayList<String>()
            val mimes = ArrayList<String>()
            val error = runCatching {
                s.receive(File(app.filesDir, "astp-partial"), object : Session.ReceiveListener {
                    override fun approve(peer: Session.Peer, o: Protocol.Offer): Boolean {
                        val known = if (trusted(app, peer.id)) "Paired device" else "NEW device: both screens must show the same code"
                        val ok = ask(LinkQuestion("ACCEPT FROM ${peer.name}?",
                            "Code ${peer.code}\n$known\n${o.files.size} files, ${Files.fmt(o.totalSize())}\n" +
                                o.files.take(5).joinToString("\n") { it.path }))
                        if (ok) {
                            trust(app, peer.id)
                            peerName = peer.name
                            offer = o
                        }
                        return ok
                    }

                    override fun received(verified: File, meta: Protocol.FileMeta) {
                        val uri = Files.saveReceived(app, meta.path.substringAfterLast('/'), meta.mime, FileInputStream(verified))
                            ?: throw IOException("could not save ${meta.path}")
                        uris.add(uri)
                        mimes.add(meta.mime)
                    }

                    override fun update(done: Long, total: Long) = report(done, total)
                })
            }.exceptionOrNull()
            main.post {
                busy = false
                question = null
                status = error?.message ?: if (offer != null) "RECEIVED - SAVED IN Downloads / AirShare" else "REQUEST REJECTED"
                val o = offer
                if (error == null && o != null && o.text.isNotEmpty()) Air.notice = Notice("TEXT FROM $peerName", o.text, copy = o.text)
            }
            val o = offer
            if (o != null) record(peerName, false, o.files.map { it.path }, o.totalSize(), if (error == null) "DONE" else "FAILED", uris, mimes, o.text)
        }
    }

    /** Sends what is selected on the SEND tab. */
    fun send(ctx: Context, host: String, port: Int, expectedId: String? = null) {
        if (busy || Air.busy()) return
        val app = ctx.applicationContext
        val picked = Air.selection.toList()
        val text = Air.pendingText.trim()
        if (picked.isEmpty() && text.isEmpty()) {
            status = "CHOOSE FILES OR TEXT ON THE SEND TAB FIRST"
            return
        }
        busy = true
        cancelRequested = false
        session = null
        status = "PREPARING..."
        thread(isDaemon = true) {
            var peerName = host
            var bytes = 0L
            val error = runCatching {
                val used = HashSet<String>()
                val files = picked.map { item ->
                    val uri = item.uri ?: throw IOException("can't read ${item.name}")
                    fun open() = app.contentResolver.openInputStream(uri) ?: throw IOException("can't read ${item.name}")
                    var size = 0L
                    open().use { input ->
                        val buf = ByteArray(65536)
                        while (true) {
                            checkCancelled()
                            val n = input.read(buf)
                            if (n < 0) break
                            size += n
                        }
                    }
                    val base = Protocol.safeName(item.name)
                    var name = base
                    var i = 1
                    while (!used.add(name.lowercase())) name = "${i++}_$base"
                    bytes += size
                    Session.SendFile(Protocol.FileMeta(name, size, item.mime.take(127), Crypto.sha256Hex(open()))) { open() }
                }
                checkCancelled()
                val socket = Socket()
                socket.connect(InetSocketAddress(host, port), 10_000)
                val s = Session(socket, identity(app), AppSettings.myName(), "android")
                session = s
                checkCancelled()
                main.post { status = "WAITING FOR THE RECEIVER..." }
                s.send(files, text, object : Session.SendListener {
                    override fun confirmPeer(peer: Session.Peer): Boolean {
                        peerName = peer.name
                        val mismatch = expectedId?.length == 32 && expectedId != peer.id
                        if (!mismatch && trusted(app, peer.id)) return true
                        val ok = ask(LinkQuestion(if (mismatch) "DIFFERENT DEVICE: ${peer.name}" else "PAIR WITH ${peer.name}?", "Continue only if the other screen shows ${peer.code}"))
                        if (ok) trust(app, peer.id)
                        return ok
                    }

                    override fun update(done: Long, total: Long) = report(done, total)
                })
            }.exceptionOrNull()
            main.post {
                busy = false
                question = null
                status = error?.message ?: "SENT"
            }
            record(peerName, true, picked.map { it.name }, bytes, if (error == null) "DONE" else "FAILED",
                picked.mapNotNull { it.uri?.toString() }, picked.map { it.mime }, text)
        }
    }

    fun cancel() {
        cancelRequested = true
        session?.cancel()
        question?.answer(false)
    }
}
