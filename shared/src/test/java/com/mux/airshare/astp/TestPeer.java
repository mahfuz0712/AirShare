package com.mux.airshare.astp;

import java.io.*;
import java.net.*;
import java.util.*;

/** Command-line peer used by the self test and by the iOS interoperability test in CI. */
public final class TestPeer {
    /** Deterministic content so both languages can check what they received. */
    static byte[] pattern(int size) {
        byte[] b = new byte[size];
        for (int i = 0; i < size; i++) b[i] = (byte) (i * 31 + 7);
        return b;
    }

    static Session.SendFile file(String path, final byte[] data) {
        String sha = Crypto.hex(Crypto.sha256(data));
        return new Session.SendFile(new Protocol.FileMeta(path, data.length, "application/octet-stream", sha),
                () -> new ByteArrayInputStream(data));
    }

    static void receiveOnce(ServerSocket server, Crypto.Identity id, File dir, boolean accept) throws IOException {
        try (Socket s = server.accept()) {
            new Session(s, id, "Java peer", "linux").receive(new File(dir, "partial"), new Session.ReceiveListener() {
                public boolean approve(Session.Peer p, Protocol.Offer o) {
                    System.out.println("offer from " + p.platform + ", code " + p.code + ", files " + o.files.size());
                    return accept;
                }
                public void received(File f, Protocol.FileMeta m) throws IOException {
                    File out = new File(dir, "received/" + m.path);
                    out.getParentFile().mkdirs();
                    if (!f.renameTo(out)) throw new IOException("rename failed");
                }
                public void update(long d, long t) {}
            });
        }
    }

    static void sendTo(Socket s, Crypto.Identity id, List<Session.SendFile> files, String text) throws IOException {
        new Session(s, id, "Java peer", "linux").send(files, text, new Session.SendListener() {
            public boolean confirmPeer(Session.Peer p) { return true; }
            public void update(long d, long t) {}
        });
    }

    /** usage: receive <port> <dir>   |   send <port> */
    public static void main(String[] args) throws Exception {
        Crypto.Identity id = new Crypto.Identity(Crypto.newKeyPair());
        int port = Integer.parseInt(args[1]);
        if (args[0].equals("receive")) {
            try (ServerSocket server = new ServerSocket(port)) {
                System.out.println("listening");
                receiveOnce(server, id, new File(args[2]), true);
                System.out.println("received OK");
            }
        } else {
            long end = System.currentTimeMillis() + 15 * 60_000;
            while (true) {
                Socket s = new Socket();
                try {
                    s.connect(new InetSocketAddress("127.0.0.1", port), 1000);
                } catch (IOException e) {
                    if (System.currentTimeMillis() > end) throw e;
                    Thread.sleep(500);
                    continue;
                }
                sendTo(s, id, Arrays.asList(file("from-java/data.bin", pattern(300_000)), file("empty.txt", new byte[0])), "hello from java");
                System.out.println("sent OK");
                return;
            }
        }
    }
}
