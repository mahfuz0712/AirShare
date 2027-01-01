package com.mux.airshare.astp;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.math.BigInteger;
import java.security.*;
import java.security.interfaces.ECPublicKey;
import java.security.spec.*;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** Standard primitives only: ECDH / ECDSA on P-256, SHA-256, HKDF (RFC 5869), AES-256-GCM. */
public final class Crypto {
    private Crypto() {}

    public static byte[] sha256(byte[]... parts) {
        MessageDigest d = digest();
        for (byte[] p : parts) d.update(p);
        return d.digest();
    }

    static MessageDigest digest() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    public static String sha256Hex(InputStream in) throws IOException {
        try (InputStream s = in) {
            MessageDigest d = digest();
            byte[] buf = new byte[65536];
            for (int n; (n = s.read(buf)) >= 0; ) d.update(buf, 0, n);
            return hex(d.digest());
        }
    }

    public static String hex(byte[] b) {
        StringBuilder s = new StringBuilder();
        for (byte x : b) s.append(String.format("%02x", x & 255));
        return s.toString();
    }

    public static byte[] unhex(String h) throws IOException {
        if (h == null || h.length() % 2 != 0 || h.length() > 2048 || !h.matches("[0-9a-f]*")) throw new IOException("bad hex");
        byte[] out = new byte[h.length() / 2];
        for (int i = 0; i < out.length; i++) out[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
        return out;
    }

    public static byte[] hkdf(byte[] ikm, byte[] salt, String info, int len) {
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(salt, "HmacSHA256"));
            byte[] prk = mac.doFinal(ikm);
            mac.init(new SecretKeySpec(prk, "HmacSHA256"));
            byte[] out = new byte[len];
            byte[] t = new byte[0];
            for (int i = 1, off = 0; off < len; i++) {
                mac.update(t);
                mac.update(info.getBytes("UTF-8"));
                mac.update((byte) i);
                t = mac.doFinal();
                int n = Math.min(t.length, len - off);
                System.arraycopy(t, 0, out, off, n);
                off += n;
            }
            return out;
        } catch (GeneralSecurityException | IOException e) {
            throw new IllegalStateException(e);
        }
    }

    public static KeyPair newKeyPair() throws GeneralSecurityException {
        KeyPairGenerator g = KeyPairGenerator.getInstance("EC");
        g.initialize(new ECGenParameterSpec("secp256r1"));
        return g.generateKeyPair();
    }

    /** 65-byte uncompressed point: 04 || X || Y. */
    public static byte[] encodePublic(PublicKey k) {
        ECPoint w = ((ECPublicKey) k).getW();
        byte[] out = new byte[65];
        out[0] = 4;
        put32(w.getAffineX(), out, 1);
        put32(w.getAffineY(), out, 33);
        return out;
    }

    private static void put32(BigInteger v, byte[] out, int at) {
        byte[] b = v.toByteArray();
        int n = Math.min(b.length, 32);
        System.arraycopy(b, b.length - n, out, at + 32 - n, n);
    }

    public static PublicKey decodePublic(byte[] raw) throws GeneralSecurityException {
        if (raw.length != 65 || raw[0] != 4) throw new GeneralSecurityException("bad public key");
        BigInteger x = new BigInteger(1, java.util.Arrays.copyOfRange(raw, 1, 33));
        BigInteger y = new BigInteger(1, java.util.Arrays.copyOfRange(raw, 33, 65));
        AlgorithmParameters params = AlgorithmParameters.getInstance("EC");
        params.init(new ECGenParameterSpec("secp256r1"));
        ECParameterSpec spec = params.getParameterSpec(ECParameterSpec.class);
        // reject points that are not on the curve (invalid-curve attack)
        BigInteger p = ((ECFieldFp) spec.getCurve().getField()).getP();
        BigInteger right = x.multiply(x).add(spec.getCurve().getA()).multiply(x).add(spec.getCurve().getB()).mod(p);
        if (x.compareTo(p) >= 0 || y.compareTo(p) >= 0 || !y.multiply(y).mod(p).equals(right))
            throw new GeneralSecurityException("point not on curve");
        return KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(new ECPoint(x, y), spec));
    }

    static byte[] ecdh(PrivateKey mine, byte[] theirs) throws GeneralSecurityException {
        KeyAgreement a = KeyAgreement.getInstance("ECDH");
        a.init(mine);
        a.doPhase(decodePublic(theirs), true);
        return a.generateSecret();
    }

    /** Long-term device identity. The device id is derived from the public key, so it cannot be spoofed. */
    public static final class Identity {
        public final KeyPair keys;
        public final byte[] publicRaw;
        public final String id;

        public Identity(KeyPair keys) {
            this.keys = keys;
            this.publicRaw = encodePublic(keys.getPublic());
            this.id = idOf(publicRaw);
        }

        public static String idOf(byte[] publicRaw) {
            return hex(sha256(publicRaw)).substring(0, 32);
        }

        byte[] sign(byte[] data) throws GeneralSecurityException {
            Signature s = Signature.getInstance("SHA256withECDSA");
            s.initSign(keys.getPrivate());
            s.update(data);
            return s.sign();
        }

        /** [file] must be in app-private storage. */
        public static Identity loadOrCreate(File file) throws IOException, GeneralSecurityException {
            if (file.exists()) {
                try (DataInputStream in = new DataInputStream(new FileInputStream(file))) {
                    byte[] priv = new byte[in.readUnsignedShort()];
                    in.readFully(priv);
                    byte[] pub = new byte[65];
                    in.readFully(pub);
                    PrivateKey k = KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(priv));
                    return new Identity(new KeyPair(decodePublic(pub), k));
                }
            }
            Identity id = new Identity(newKeyPair());
            if (file.getParentFile() != null) file.getParentFile().mkdirs();
            file.createNewFile();
            file.setReadable(false, false);
            file.setReadable(true, true);
            try (DataOutputStream out = new DataOutputStream(new FileOutputStream(file))) {
                byte[] priv = id.keys.getPrivate().getEncoded();
                out.writeShort(priv.length);
                out.write(priv);
                out.write(id.publicRaw);
            }
            return id;
        }
    }

    static boolean verify(byte[] publicRaw, byte[] data, byte[] sig) throws GeneralSecurityException {
        Signature s = Signature.getInstance("SHA256withECDSA");
        s.initVerify(decodePublic(publicRaw));
        s.update(data);
        return s.verify(sig);
    }
}
