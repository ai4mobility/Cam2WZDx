package edu.usf.cam2wzdx

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Joins a dashcam access point (no internet) and proxies HTTP for that network
 * only. The process is not bound to the Wi-Fi, so checker uploads keep using
 * the default network (cellular, when the dashcam AP cannot route them).
 *
 * This path needs a real phone. The emulator demo leaves binding off and talks
 * to 10.0.2.2 directly.
 */
class DashcamProxy {
    @Volatile private var network: Network? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var server: ServerSocket? = null
    @Volatile private var running = false

    /** Address of the joined dashcam network's access point, once known. */
    @Volatile private var gatewayHost: String? = null

    fun status(context: Context): Map<String, Any?> {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        var cellular = false
        for (n in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            ) {
                cellular = true
            }
        }
        return mapOf(
            "bound" to (network != null),
            "proxyPort" to (server?.localPort ?: 0),
            "cellular" to cellular,
            "gateway" to gateway(cm),
        )
    }

    /**
     * Address of the Wi-Fi access point. A dashcam is its own access point, so
     * this is the dashcam's address whatever brand it is. Prefers the network
     * this proxy joined; otherwise any Wi-Fi the phone is on.
     */
    private fun gateway(cm: ConnectivityManager): String? {
        val candidates = ArrayList<Network>()
        network?.let { candidates.add(it) }
        candidates.addAll(cm.allNetworks)
        for (n in candidates) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue
            val lp = cm.getLinkProperties(n) ?: continue
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val dhcp = lp.dhcpServerAddress
                if (dhcp != null && !dhcp.isAnyLocalAddress) return dhcp.hostAddress
            }
            for (route in lp.routes) {
                val g = route.gateway ?: continue
                if (route.isDefaultRoute && g is Inet4Address && !g.isAnyLocalAddress) return g.hostAddress
            }
        }
        return null
    }

    fun stop(context: Context) {
        running = false
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        callback?.let {
            try {
                cm.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        callback = null
        network = null
        gatewayHost = null
        try {
            server?.close()
        } catch (_: Exception) {
        }
        server = null
    }

    fun start(context: Context, ssid: String, password: String, allowedHost: String, result: MethodChannel.Result) {
        // The dashcam address may be blank: the app finds it after joining.
        if (ssid.isBlank()) {
            result.error("BAD_ARGS", "The dashcam Wi-Fi name is required", null)
            return
        }
        stop(context)
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val spec = WifiNetworkSpecifier.Builder().setSsid(ssid).apply {
            if (password.isNotEmpty()) setWpa2Passphrase(password)
        }.build()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(spec)
            .build()
        val replied = AtomicBoolean(false)
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(available: Network) {
                network = available
                gatewayHost = gateway(cm)
                try {
                    val port = ensureProxy(allowedHost)
                    if (replied.compareAndSet(false, true)) {
                        result.success(mapOf("port" to port))
                    }
                } catch (e: Exception) {
                    if (replied.compareAndSet(false, true)) {
                        result.error("PROXY", e.message, null)
                    }
                }
            }

            override fun onUnavailable() {
                if (replied.compareAndSet(false, true)) {
                    result.error(
                        "UNAVAILABLE",
                        "Could not join $ssid. Accept the system Wi-Fi prompt, or dismiss it and try again.",
                        null,
                    )
                }
            }
        }
        callback = cb
        try {
            cm.requestNetwork(request, cb, 60_000)
        } catch (e: SecurityException) {
            result.error("PERMISSION", e.message ?: "Wi-Fi permission denied", null)
        }
    }

    private fun ensureProxy(allowedHost: String): Int {
        val existing = server
        if (existing != null && running && !existing.isClosed) return existing.localPort
        val ss = ServerSocket()
        ss.reuseAddress = true
        ss.bind(InetSocketAddress("127.0.0.1", 0))
        server = ss
        running = true
        thread(name = "cam2wzdx-proxy", isDaemon = true) {
            while (running && !ss.isClosed) {
                try {
                    val client = ss.accept()
                    thread(name = "cam2wzdx-proxy-conn", isDaemon = true) {
                        handleClient(client, allowedHost)
                    }
                } catch (_: Exception) {
                    break
                }
            }
        }
        return ss.localPort
    }

    private fun handleClient(client: Socket, allowedHost: String) {
        client.soTimeout = 20_000
        var upstream: Socket? = null
        try {
            val header = readHeader(client.getInputStream())
            val first = header.lineSequence().firstOrNull() ?: ""
            if (first.startsWith("CONNECT ", ignoreCase = true)) {
                upstream = tunnel(client, first, allowedHost)
                return
            }
            val target = header.lineSequence()
                .firstOrNull { it.startsWith("X-Upstream-Url:", ignoreCase = true) }
                ?.substringAfter(':')
                ?.trim()
            if (target.isNullOrEmpty()) {
                writeStatus(client, 400, "missing X-Upstream-Url")
                return
            }
            val uri = URI(target)
            val host = uri.host ?: ""
            if (!allowed(host, allowedHost)) {
                writeStatus(client, 403, "host not allowed")
                return
            }
            val port = if (uri.port > 0) uri.port else 80
            val path = buildString {
                append(if (uri.rawPath.isNullOrEmpty()) "/" else uri.rawPath)
                if (!uri.rawQuery.isNullOrEmpty()) {
                    append('?')
                    append(uri.rawQuery)
                }
            }
            val net = network
            if (net == null) {
                writeStatus(client, 503, "dashcam network not bound")
                return
            }
            val socket = Socket()
            upstream = socket
            net.bindSocket(socket)
            socket.connect(InetSocketAddress(host, port), 8_000)
            socket.soTimeout = 20_000
            socket.getOutputStream().apply {
                write("GET $path HTTP/1.1\r\nHost: $host\r\nConnection: close\r\n\r\n".toByteArray())
                flush()
            }
            val buf = ByteArray(8192)
            val from = socket.getInputStream()
            val to = client.getOutputStream()
            while (true) {
                val n = from.read(buf)
                if (n < 0) break
                to.write(buf, 0, n)
                to.flush()
            }
        } catch (_: Exception) {
        } finally {
            try {
                upstream?.close()
            } catch (_: Exception) {
            }
            try {
                client.close()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * `CONNECT host:port`: a raw two-way pipe to the dashcam, for protocols
     * that are not plain HTTP GET (RTSP live view). Same host rule as above.
     */
    private fun tunnel(client: Socket, requestLine: String, allowedHost: String): Socket? {
        val hostPort = requestLine.split(' ').getOrNull(1) ?: ""
        val host = hostPort.substringBeforeLast(':')
        val port = hostPort.substringAfterLast(':', "").toIntOrNull()
        if (host.isEmpty() || port == null || port !in 1..65535) {
            writeStatus(client, 400, "bad CONNECT target")
            return null
        }
        if (!allowed(host, allowedHost)) {
            writeStatus(client, 403, "host not allowed")
            return null
        }
        val net = network
        if (net == null) {
            writeStatus(client, 503, "dashcam network not bound")
            return null
        }
        val socket = Socket()
        try {
            net.bindSocket(socket)
            socket.connect(InetSocketAddress(host, port), 5_000)
        } catch (e: Exception) {
            try {
                socket.close()
            } catch (_: Exception) {
            }
            writeStatus(client, 502, "cannot reach dashcam")
            return null
        }
        socket.soTimeout = 20_000
        socket.tcpNoDelay = true
        client.getOutputStream().apply {
            write("HTTP/1.1 200 Connection Established\r\n\r\n".toByteArray())
            flush()
        }
        val back = thread(name = "cam2wzdx-tunnel-down", isDaemon = true) {
            try {
                val buf = ByteArray(8192)
                val from = socket.getInputStream()
                val to = client.getOutputStream()
                while (true) {
                    val n = from.read(buf)
                    if (n < 0) break
                    to.write(buf, 0, n)
                    to.flush()
                }
            } catch (_: Exception) {
            } finally {
                try {
                    client.close()
                } catch (_: Exception) {
                }
            }
        }
        try {
            val buf = ByteArray(8192)
            val from = client.getInputStream()
            val to = socket.getOutputStream()
            while (true) {
                val n = from.read(buf)
                if (n < 0) break
                to.write(buf, 0, n)
                to.flush()
            }
        } catch (_: Exception) {
        } finally {
            try {
                socket.close()
            } catch (_: Exception) {
            }
            back.join(1_000)
        }
        return socket
    }

    private fun readHeader(input: InputStream): String {
        val buf = ByteArrayOutputStream()
        var prev = 0
        while (buf.size() < 16384) {
            val b = input.read()
            if (b < 0) break
            buf.write(b)
            if (prev == '\r'.code && b == '\n'.code) {
                val text = buf.toString(Charsets.ISO_8859_1.name())
                if (text.endsWith("\r\n\r\n")) return text
            }
            prev = b
        }
        return buf.toString(Charsets.ISO_8859_1.name())
    }

    private fun writeStatus(client: Socket, code: Int, message: String) {
        val body = message.toByteArray()
        val head = "HTTP/1.1 $code $message\r\nContent-Type: text/plain\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        val out = client.getOutputStream()
        out.write(head.toByteArray())
        out.write(body)
        out.flush()
    }

    /**
     * The proxy only talks to the dashcam: the address the user typed, the
     * joined network's own access point, or another local (private) address.
     */
    private fun allowed(host: String, allowedHost: String): Boolean {
        if (allowedHost.isNotEmpty() && host.equals(allowedHost, ignoreCase = true)) return true
        if (host == gatewayHost) return true
        return isPrivate(host)
    }

    private fun isPrivate(host: String): Boolean {
        val addr = try {
            InetAddress.getByName(host)
        } catch (_: Exception) {
            return false
        }
        return addr.isSiteLocalAddress || addr.isLoopbackAddress
    }
}
