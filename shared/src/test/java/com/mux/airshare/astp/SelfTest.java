package com.mux.airshare.astp;

import java.io.*;
import java.net.*;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;

public final class SelfTest {
    static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
    }

    public static void main(String[] args) throws Exception {
        check(Protocol.validPath("a/b c.txt"), "valid path");
        for (String bad : new String[]{"", "/etc/passwd", "../x", "a/../b", "a//b", "a\\b", "C:x", "a/.", "con.txt", "x\u0001", "end."})
            check(!Protocol.validPath(bad), "rejects " + bad);
        for (String n : new String[]{"../..", "a/b", "nul", "", "..", "x".repeat(400) + ".jpg"})
            check(Protocol.validPath(Protocol.safeName(n)), "safeName " + n);
        for (String n : new String[]{"x".repeat(59) + " tail", "x".repeat(59) + "\ud83d\ude00tail"}) {
            String safe = Protocol.safeName(n);
            check(Protocol.validPath(safe) && new String(safe.getBytes("UTF-8"), "UTF-8").equals(safe), "safeName cut " + safe);
        }
        check(Crypto.hex(Crypto.hkdf(Crypto.unhex("0b".repeat(22)), Crypto.unhex("000102030405060708090a0b0c"),
                new String(Crypto.unhex("f0f1f2f3f4f5f6f7f8f9"), "ISO-8859-1"), 16)).length() == 32, "hkdf length");
        check(Json.parseObject(Json.write(Json.obj("a", "q\"\\\n\u2603", "n", 5L))).get("a").equals("q\"\\\n\u2603"), "json");

        File dir = Files.createTempDirectory("astp").toFile();
        Crypto.Identity a = Crypto.Identity.loadOrCreate(new File(dir, "a.key"));
        check(Crypto.Identity.loadOrCreate(new File(dir, "a.key")).id.equals(a.id), "identity persists");
        Crypto.Identity b = new Crypto.Identity(Crypto.newKeyPair());
        ExecutorService pool = Executors.newSingleThreadExecutor();
        byte[] data = TestPeer.pattern(1_000_000);

        try (ServerSocket server = new ServerSocket(0)) {
            // full transfer with a folder, an empty file and text
            Future<?> r = pool.submit(() -> { TestPeer.receiveOnce(server, b, dir, true); return null; });
            TestPeer.sendTo(new Socket("127.0.0.1", server.getLocalPort()), a,
                    Arrays.asList(TestPeer.file("folder/big.bin", data), TestPeer.file("e", new byte[0])), "hi");
            r.get(30, TimeUnit.SECONDS);
            check(Arrays.equals(Files.readAllBytes(new File(dir, "received/folder/big.bin").toPath()), data), "content");

            // resume: a partial file from an earlier attempt is reused
            new File(dir, "received/folder/big.bin").delete();
            File partial = new File(dir, "partial/" + a.id + "-" + Crypto.hex(Crypto.sha256(data)));
            Files.write(partial.toPath(), Arrays.copyOf(data, 400_000));
            r = pool.submit(() -> { TestPeer.receiveOnce(server, b, dir, true); return null; });
            TestPeer.sendTo(new Socket("127.0.0.1", server.getLocalPort()), a,
                    Collections.singletonList(TestPeer.file("folder/big.bin", data)), "");
            r.get(30, TimeUnit.SECONDS);
            check(Arrays.equals(Files.readAllBytes(new File(dir, "received/folder/big.bin").toPath()), data), "resumed content");

            // rejection
            r = pool.submit(() -> { TestPeer.receiveOnce(server, b, dir, false); return null; });
            boolean rejected = false;
            try {
                TestPeer.sendTo(new Socket("127.0.0.1", server.getLocalPort()), a,
                        Collections.singletonList(TestPeer.file("no.bin", data)), "");
            } catch (Session.Rejected e) {
                rejected = true;
            }
            r.get(30, TimeUnit.SECONDS);
            check(rejected && !new File(dir, "received/no.bin").exists(), "rejected");

            // two files with the same content are both delivered
            r = pool.submit(() -> { TestPeer.receiveOnce(server, b, dir, true); return null; });
            TestPeer.sendTo(new Socket("127.0.0.1", server.getLocalPort()), a,
                    Arrays.asList(TestPeer.file("one.bin", data), TestPeer.file("two.bin", data)), "");
            r.get(30, TimeUnit.SECONDS);
            check(new File(dir, "received/one.bin").length() == data.length && new File(dir, "received/two.bin").length() == data.length, "same content");

            // cancel works while the receiver has stopped reading
            CountDownLatch stalled = new CountDownLatch(1), release = new CountDownLatch(1);
            r = pool.submit(() -> {
                try (Socket s = server.accept()) {
                    new Session(s, b, "stalled", "linux").receive(new File(dir, "stall"), new Session.ReceiveListener() {
                        public boolean approve(Session.Peer p, Protocol.Offer o) { return true; }
                        public void received(File f, Protocol.FileMeta m) {}
                        public void update(long d, long t) {
                            stalled.countDown();
                            try { release.await(); } catch (InterruptedException ignored) {}
                        }
                    });
                } catch (IOException expected) {
                }
                return null;
            });
            final Session sender = new Session(new Socket("127.0.0.1", server.getLocalPort()), a, "s", "linux");
            final byte[] large = new byte[32 << 20];
            Thread t = new Thread(() -> {
                try {
                    sender.send(Collections.singletonList(TestPeer.file("large", large)), "", new Session.SendListener() {
                        public boolean confirmPeer(Session.Peer p) { return true; }
                        public void update(long d, long total) {}
                    });
                } catch (IOException expected) {
                }
            });
            t.start();
            check(stalled.await(20, TimeUnit.SECONDS), "receiver stalled");
            Thread.sleep(1000);
            sender.cancel();
            t.join(10_000);
            check(!t.isAlive(), "cancel unblocks a stalled send");
            release.countDown();
            r.get(30, TimeUnit.SECONDS);

            // a peer trickling bytes is cut off by the handshake deadline
            r = pool.submit(() -> {
                try {
                    TestPeer.receiveOnce(server, b, dir, true);
                } catch (IOException expected) {
                }
                return null;
            });
            try (Socket slow = new Socket("127.0.0.1", server.getLocalPort())) {
                long start = System.currentTimeMillis();
                slow.getOutputStream().write(new byte[]{0, 0, 0, 38});
                while (!r.isDone() && System.currentTimeMillis() - start < 40_000) {
                    try { slow.getOutputStream().write(1); } catch (IOException closed) { break; }
                    Thread.sleep(2000);
                }
                r.get(5, TimeUnit.SECONDS);
                check(System.currentTimeMillis() - start < 25_000, "handshake deadline");
            }
        }
        pool.shutdown();
        System.out.println("ALL ASTP SELF TESTS PASSED");
    }
}
