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
        }
        pool.shutdown();
        System.out.println("ALL ASTP SELF TESTS PASSED");
    }
}
