package com.mux.airshare.astp;

import java.io.*;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.*;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * One ASTP/1 connection. The side that opens the TCP connection is the sender.
 * All methods except cancel() block and must run off the UI thread.
 */
public final class Session {
    private static final int T_CONTROL = 1, T_DATA = 2;
    private static final int HANDSHAKE_SECONDS = 15, OFFER_SECONDS = 180, STALL_SECONDS = 180;
    private static final ScheduledThreadPoolExecutor TIMER = new ScheduledThreadPoolExecutor(1, new ThreadFactory() {
        @Override public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "astp-timer");
            t.setDaemon(true);
            return t;
        }
    });

    /** Closes the socket after [seconds] unless cancelled; this unblocks any read or write. */
    private ScheduledFuture<?> deadline(int seconds) {
        return TIMER.schedule(new Runnable() {
            @Override public void run() {
                close();
            }
        }, seconds, TimeUnit.SECONDS);
    }

    public static final class Peer {
        public final String id, name, platform, code;

        Peer(String id, String name, String platform, String code) {
            this.id = id;
            this.name = name;
            this.platform = platform;
            this.code = code;
        }
    }

    public interface Source {
        InputStream open() throws IOException;
    }

    public static final class SendFile {
        final Protocol.FileMeta meta;
        final Source source;

        public SendFile(Protocol.FileMeta meta, Source source) {
            this.meta = meta;
            this.source = source;
        }
    }

    public interface Progress {
        void update(long done, long total);
    }

    public interface SendListener extends Progress {
        /** Called once the channel is secure. For a new device, ask the user to compare the code. */
        boolean confirmPeer(Peer peer);
    }

    public interface ReceiveListener extends Progress {
        /** Blocks until the user accepts or rejects. */
        boolean approve(Peer peer, Protocol.Offer offer);

        /** A verified file. Move or copy it to its final place; the partial file may be deleted afterwards. */
        void received(File verified, Protocol.FileMeta meta) throws IOException;
    }

    public static final class Rejected extends IOException {
        Rejected() { super("The other device rejected the request"); }
    }

    public static final class Cancelled extends IOException {
        Cancelled(String who) { super("Transfer cancelled by " + who); }
    }

    private final Socket socket;
    private final Crypto.Identity identity;
    private final String name, platform;
    private DataInputStream in;
    private DataOutputStream out;
    private SecretKeySpec sendKey, receiveKey;
    private long sendCounter, receiveCounter;
    private volatile boolean cancelled;

    public Session(Socket socket, Crypto.Identity identity, String name, String platform) {
        this.socket = socket;
        this.identity = identity;
        this.name = name.length() > 40 ? name.substring(0, 40) : name;
        this.platform = platform;
    }

    public void cancel() {
        cancelled = true;
        // The write lock may be held by a stalled data write, so closing must not depend on it.
        deadline(2);
        new Thread(new Runnable() {
            @Override public void run() {
                try {
                    if (sendKey != null) control(Json.obj("t", "cancel"));
                } catch (IOException ignored) {
                }
                close();
            }
        }).start();
    }

    private void close() {
        try {
            socket.close();
        } catch (IOException ignored) {
        }
    }

    // ---- framing -------------------------------------------------------------------------------

    private void writeRaw(byte[] body) throws IOException {
        out.writeInt(body.length);
        out.write(body);
        out.flush();
    }

    private byte[] readRaw(int max) throws IOException {
        int n = in.readInt();
        if (n <= 0 || n > max) throw new IOException("bad frame length");
        byte[] b = new byte[n];
        in.readFully(b);
        return b;
    }

    private static byte[] aead(int mode, SecretKeySpec key, long counter, byte[] data, int len) throws IOException {
        try {
            Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
            c.init(mode, key, new GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(counter).array()));
            return c.doFinal(data, 0, len);
        } catch (GeneralSecurityException e) {
            throw new IOException("decryption failed", e);
        }
    }

    private synchronized void writeSecure(byte[] plain, int len) throws IOException {
        writeRaw(aead(Cipher.ENCRYPT_MODE, sendKey, sendCounter++, plain, len));
    }

    private byte[] readSecure() throws IOException {
        byte[] b = readRaw(Protocol.MAX_FRAME);
        return aead(Cipher.DECRYPT_MODE, receiveKey, receiveCounter++, b, b.length);
    }

    private void control(Map<String, Object> m) throws IOException {
        byte[] json = Json.write(m).getBytes("UTF-8");
        if (json.length > Protocol.MAX_CONTROL) throw new IOException("message too large: send fewer files at once");
        byte[] plain = new byte[json.length + 1];
        plain[0] = T_CONTROL;
        System.arraycopy(json, 0, plain, 1, json.length);
        writeSecure(plain, plain.length);
    }

    private static Map<String, Object> parse(byte[] plain) throws IOException {
        if (plain.length < 2 || plain[0] != T_CONTROL) throw new IOException("unexpected frame");
        return Json.parseObject(new String(plain, 1, plain.length - 1, "UTF-8"));
    }

    private Map<String, Object> expect(String type) throws IOException {
        Map<String, Object> m = parse(readSecure());
        if ("cancel".equals(m.get("t"))) throw new Cancelled("the other device");
        if (type.equals("accept") && "reject".equals(m.get("t"))) throw new Rejected();
        if (!type.equals(m.get("t"))) throw new IOException("unexpected message");
        return m;
    }

    // ---- handshake -----------------------------------------------------------------------------

    private static byte[] hello(int type, byte[] eph, byte[] nonce) {
        return ByteBuffer.allocate(1 + eph.length + nonce.length).put((byte) type).put(eph).put(nonce).array();
    }

    private static byte[] commitment(byte[] hello) {
        return ByteBuffer.allocate(38).put(new byte[]{'A', 'S', 'T', 'P', 1, 1}).put(Crypto.sha256(hello)).array();
    }

    private Peer handshake(boolean initiator) throws IOException, GeneralSecurityException {
        socket.setSoTimeout(15_000);
        socket.setTcpNoDelay(true);
        in = new DataInputStream(new BufferedInputStream(socket.getInputStream(), 65536));
        out = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream(), 65536));
        KeyPair eph = Crypto.newKeyPair();
        byte[] nonce = new byte[32];
        new SecureRandom().nextBytes(nonce);
        byte[] mine = hello(initiator ? 3 : 2, Crypto.encodePublic(eph.getPublic()), nonce);
        byte[] m1, m2, m3;
        if (initiator) {
            m3 = mine;
            m1 = commitment(m3);
            writeRaw(m1);
            m2 = readRaw(Protocol.MAX_HANDSHAKE);
            writeRaw(m3);
        } else {
            m2 = mine;
            m1 = readRaw(Protocol.MAX_HANDSHAKE);
            if (m1.length != 38) throw new IOException("not an Air Share peer");
            writeRaw(m2);
            m3 = readRaw(Protocol.MAX_HANDSHAKE);
            if (!MessageDigest.isEqual(m1, commitment(m3))) throw new IOException("handshake commitment mismatch");
        }
        byte[] theirs = initiator ? m2 : m3;
        if (theirs.length != 98 || theirs[0] != (initiator ? 2 : 3)) throw new IOException("bad hello");
        byte[] shared = Crypto.ecdh(eph.getPrivate(), Arrays.copyOfRange(theirs, 1, 66));
        byte[] transcript = Crypto.sha256(m1, m2, m3);
        byte[] keys = Crypto.hkdf(shared, transcript, "ASTP1 keys", 64);
        SecretKeySpec i2r = new SecretKeySpec(keys, 0, 32, "AES");
        SecretKeySpec r2i = new SecretKeySpec(keys, 32, 32, "AES");
        receiveKey = initiator ? r2i : i2r;
        sendKey = initiator ? i2r : r2i;
        long n = ByteBuffer.wrap(Crypto.hkdf(shared, transcript, "ASTP1 sas", 4)).getInt() & 0xffffffffL;
        String code = String.format(Locale.ROOT, "%06d", n % 1_000_000);

        if (initiator) sendAuth(1, transcript);
        Map<String, Object> a = expect("auth");
        byte[] key = Crypto.unhex(str(a, "key"));
        if (!Crypto.verify(key, authData(initiator ? 2 : 1, transcript), Crypto.unhex(str(a, "sig"))))
            throw new IOException("peer authentication failed");
        if (!initiator) sendAuth(2, transcript);
        String peerName = str(a, "name");
        return new Peer(Crypto.Identity.idOf(key), peerName.length() > 40 ? peerName.substring(0, 40) : peerName, str(a, "platform"), code);
    }

    private static byte[] authData(int role, byte[] transcript) {
        return ByteBuffer.allocate(43).put(new byte[]{'A', 'S', 'T', 'P', '1', ' ', 'a', 'u', 't', 'h'}).put((byte) role).put(transcript).array();
    }

    private void sendAuth(int role, byte[] transcript) throws IOException, GeneralSecurityException {
        control(Json.obj("t", "auth", "name", name, "platform", platform,
                "key", Crypto.hex(identity.publicRaw), "sig", Crypto.hex(identity.sign(authData(role, transcript)))));
    }

    private static String str(Map<String, Object> m, String k) throws IOException {
        if (!(m.get(k) instanceof String)) throw new IOException("missing field " + k);
        return (String) m.get(k);
    }

    // ---- sender --------------------------------------------------------------------------------

    public void send(final List<SendFile> files, String text, SendListener listener) throws IOException {
        try {
            ScheduledFuture<?> limit = deadline(HANDSHAKE_SECONDS);
            Peer peer = handshake(true);
            limit.cancel(false);
            socket.setSoTimeout(0);
            if (!listener.confirmPeer(peer)) throw new Cancelled("you");
            List<Protocol.FileMeta> metas = new ArrayList<>();
            for (SendFile f : files) metas.add(f.meta);
            // validate with the same rules the receiver applies
            Protocol.Offer draft = new Protocol.Offer(metas, text == null ? "" : text);
            Protocol.Offer offer = Protocol.Offer.fromJson(Json.parseObject(Json.write(draft.toJson())));
            socket.setSoTimeout(120_000);
            control(offer.toJson());
            Object list = expect("accept").get("offsets");
            if (!(list instanceof List) || ((List<?>) list).size() != files.size()) throw new IOException("bad accept");
            List<?> offsets = (List<?>) list;

            // Read concurrently so a cancel from the receiver is seen while data is still being written.
            final AtomicReference<IOException> failure = new AtomicReference<>();
            final boolean[] done = {false};
            socket.setSoTimeout(0);
            Thread reader = new Thread(new Runnable() {
                @Override public void run() {
                    try {
                        while (true) {
                            Map<String, Object> m = parse(readSecure());
                            if ("done".equals(m.get("t"))) {
                                done[0] = true;
                                return;
                            }
                            if ("cancel".equals(m.get("t"))) throw new Cancelled("the receiver");
                            if ("fileResult".equals(m.get("t")) && !Boolean.TRUE.equals(m.get("ok")))
                                throw new IOException("integrity check failed on the receiver");
                        }
                    } catch (IOException e) {
                        failure.set(e);
                        close();
                    }
                }
            });
            reader.start();

            long total = offer.totalSize(), sent = 0;
            byte[] frame = new byte[13 + Protocol.CHUNK];
            try {
                for (int i = 0; i < files.size(); i++) {
                    Protocol.FileMeta meta = files.get(i).meta;
                    if (!(offsets.get(i) instanceof Long)) throw new IOException("bad offset");
                    long off = (Long) offsets.get(i);
                    if (off < 0 || off > meta.size) throw new IOException("bad offset");
                    try (InputStream src = files.get(i).source.open()) {
                        skip(src, off);
                        sent += off;
                        while (off < meta.size) {
                            int n = src.read(frame, 13, (int) Math.min(Protocol.CHUNK, meta.size - off));
                            if (n < 0) throw new IOException("file changed while sending: " + meta.path);
                            ByteBuffer.wrap(frame).put((byte) T_DATA).putInt(i).putLong(off);
                            ScheduledFuture<?> stall = deadline(STALL_SECONDS);
                            writeSecure(frame, 13 + n);
                            stall.cancel(false);
                            off += n;
                            sent += n;
                            listener.update(sent, total);
                        }
                    }
                    control(Json.obj("t", "fileEnd", "i", i));
                }
                control(Json.obj("t", "done"));
                reader.join(120_000);
            } catch (InterruptedException e) {
                throw new IOException(e);
            } catch (IOException e) {
                try {
                    reader.join(1000);
                } catch (InterruptedException ignored) {
                }
                if (!cancelled && failure.get() instanceof Cancelled) throw failure.get();
                throw e;
            }
            if (!done[0]) throw failure.get() != null ? failure.get() : new IOException("no confirmation from the receiver");
        } catch (GeneralSecurityException e) {
            throw new IOException("secure handshake failed", e);
        } catch (IOException e) {
            throw cancelled ? new Cancelled("you") : e;
        } finally {
            close();
        }
    }

    /** Hands every verified file to the app; files completed before an interruption are kept. */
    private static void deliver(File[] verified, Protocol.Offer offer, ReceiveListener listener) throws IOException {
        for (int i = 0; i < verified.length; i++) {
            if (verified[i] == null || !verified[i].exists()) continue;
            listener.received(verified[i], offer.files.get(i));
            verified[i].delete();
        }
    }

    private static void skip(InputStream in, long n) throws IOException {
        while (n > 0) {
            long k = in.skip(n);
            if (k <= 0) {
                if (in.read() < 0) throw new EOFException();
                k = 1;
            }
            n -= k;
        }
    }

    // ---- receiver ------------------------------------------------------------------------------

    /** @param partialDir app-private directory that keeps unfinished files so a retry can resume. */
    public void receive(File partialDir, ReceiveListener listener) throws IOException {
        try {
            ScheduledFuture<?> limit = deadline(HANDSHAKE_SECONDS);
            Peer peer = handshake(false);
            limit.cancel(false);
            socket.setSoTimeout(OFFER_SECONDS * 1000);
            limit = deadline(OFFER_SECONDS);
            Protocol.Offer offer = Protocol.Offer.fromJson(expect("offer"));
            limit.cancel(false);
            if (!listener.approve(peer, offer)) {
                control(Json.obj("t", "reject"));
                return;
            }
            if (!partialDir.isDirectory() && !partialDir.mkdirs()) throw new IOException("no storage");
            int n = offer.files.size();
            File[] parts = new File[n];
            List<Object> offsets = new ArrayList<>();
            HashSet<String> used = new HashSet<>();
            long total = offer.totalSize(), got = 0, missing = 0;
            for (int i = 0; i < n; i++) {
                Protocol.FileMeta meta = offer.files.get(i);
                parts[i] = new File(partialDir, peer.id + "-" + meta.sha256);
                long off = used.add(meta.sha256) ? parts[i].length() : 0;
                if (off > meta.size) off = 0;
                offsets.add(off);
                missing += meta.size - off;
            }
            if (partialDir.getUsableSpace() < missing) throw new IOException("not enough free space");
            socket.setSoTimeout(60_000);
            control(Json.obj("t", "accept", "offsets", offsets));

            File[] verified = new File[n];
            try {
                for (int i = 0; i < n; i++) {
                    Protocol.FileMeta meta = offer.files.get(i);
                    long off = (Long) offsets.get(i);
                    MessageDigest digest = Crypto.digest();
                    try (RandomAccessFile file = new RandomAccessFile(parts[i], "rw")) {
                        file.setLength(off);
                        byte[] buf = new byte[65536];
                        for (long left = off; left > 0; ) {
                            int r = file.read(buf, 0, (int) Math.min(buf.length, left));
                            if (r < 0) throw new EOFException();
                            digest.update(buf, 0, r);
                            left -= r;
                        }
                        got += off;
                        while (true) {
                            byte[] f = readSecure();
                            if (f.length > 13 && f[0] == T_DATA) {
                                ByteBuffer h = ByteBuffer.wrap(f, 1, 12);
                                int index = h.getInt();
                                long at = h.getLong();
                                int len = f.length - 13;
                                if (index != i || at != off || len > Protocol.MAX_CHUNK || off + len > meta.size)
                                    throw new IOException("bad data chunk");
                                file.write(f, 13, len);
                                digest.update(f, 13, len);
                                off += len;
                                got += len;
                                listener.update(got, total);
                            } else {
                                Map<String, Object> m = parse(f);
                                if ("cancel".equals(m.get("t"))) throw new Cancelled("the sender");
                                if (!"fileEnd".equals(m.get("t")) || !Long.valueOf(i).equals(m.get("i")) || off != meta.size)
                                    throw new IOException("unexpected message");
                                break;
                            }
                        }
                    }
                    boolean ok = Crypto.hex(digest.digest()).equals(meta.sha256);
                    if (ok) {
                        // set aside: a later file with the same content reuses the partial name
                        verified[i] = new File(partialDir, parts[i].getName() + ".done" + i);
                        verified[i].delete();
                        if (!parts[i].renameTo(verified[i])) throw new IOException("storage error");
                    } else {
                        parts[i].delete();
                    }
                    control(Json.obj("t", "fileResult", "i", i, "ok", ok));
                    if (!ok) throw new IOException("integrity check failed: " + meta.path);
                }
            } catch (IOException e) {
                deliver(verified, offer, listener);
                throw e;
            }
            expect("done");
            control(Json.obj("t", "done"));
            close();
            // Copying can take minutes (Android MediaStore), so it happens with the network finished.
            deliver(verified, offer, listener);
        } catch (GeneralSecurityException e) {
            throw new IOException("secure handshake failed", e);
        } catch (IOException e) {
            throw cancelled ? new Cancelled("you") : e;
        } finally {
            close();
        }
    }
}
