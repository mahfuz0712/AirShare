package com.mux.airshare.astp;

import java.io.IOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** Constants, metadata model and validation. See docs/TRANSFER_PROTOCOL.md. */
public final class Protocol {
    private Protocol() {}

    public static final String SERVICE_TYPE = "_airshare-astp._tcp";
    public static final int CHUNK = 64 * 1024;
    public static final int MAX_CHUNK = 256 * 1024;
    public static final int MAX_FRAME = MAX_CHUNK + 64;
    public static final int MAX_CONTROL = MAX_FRAME - 64;
    public static final int MAX_HANDSHAKE = 128;
    public static final int MAX_FILES = 1000;
    public static final int MAX_TEXT = 32 * 1024;
    public static final long MAX_FILE_SIZE = 1L << 40;

    public static final class FileMeta {
        public final String path, mime, sha256;
        public final long size;

        public FileMeta(String path, long size, String mime, String sha256) {
            this.path = path;
            this.size = size;
            this.mime = mime;
            this.sha256 = sha256;
        }
    }

    public static final class Offer {
        public final List<FileMeta> files;
        public final String text;

        public Offer(List<FileMeta> files, String text) {
            this.files = files;
            this.text = text;
        }

        public long totalSize() {
            long t = 0;
            for (FileMeta f : files) t += f.size;
            return t;
        }

        Map<String, Object> toJson() {
            List<Object> l = new ArrayList<>();
            for (FileMeta f : files) l.add(Json.obj("path", f.path, "size", f.size, "mime", f.mime, "sha256", f.sha256));
            return Json.obj("t", "offer", "files", l, "text", text);
        }

        static Offer fromJson(Map<String, Object> m) throws IOException {
            Object list = m.get("files");
            if (!(list instanceof List) || ((List<?>) list).size() > MAX_FILES) throw new IOException("bad file list");
            List<FileMeta> out = new ArrayList<>();
            HashSet<String> seen = new HashSet<>();
            for (Object o : (List<?>) list) {
                if (!(o instanceof Map)) throw new IOException("bad file entry");
                Map<?, ?> f = (Map<?, ?>) o;
                if (!(f.get("path") instanceof String) || !(f.get("size") instanceof Long)
                        || !(f.get("sha256") instanceof String) || !(f.get("mime") instanceof String))
                    throw new IOException("bad file entry");
                String path = (String) f.get("path");
                long size = (Long) f.get("size");
                String sha = (String) f.get("sha256");
                String mime = (String) f.get("mime");
                if (!validPath(path)) throw new IOException("unsafe file path");
                if (!seen.add(path.toLowerCase(Locale.ROOT))) throw new IOException("duplicate file path");
                if (size < 0 || size > MAX_FILE_SIZE) throw new IOException("bad file size");
                if (!sha.matches("[0-9a-f]{64}")) throw new IOException("bad file hash");
                if (mime.length() > 127) throw new IOException("bad mime type");
                out.add(new FileMeta(path, size, mime, sha));
            }
            Object text = m.get("text");
            String t = text instanceof String ? (String) text : "";
            if (utf8Length(t) > MAX_TEXT) throw new IOException("text too long");
            if (out.isEmpty() && t.isEmpty()) throw new IOException("empty offer");
            return new Offer(out, t);
        }
    }

    static int utf8Length(String s) throws IOException {
        return s.getBytes("UTF-8").length;
    }

    /** Relative, '/' separated, no traversal, no characters that any supported file system rejects. */
    public static boolean validPath(String p) {
        if (p == null || p.isEmpty() || p.length() > 1024) return false;
        String[] parts = p.split("/", -1);
        if (parts.length > 16) return false;
        for (String s : parts) {
            if (s.isEmpty() || s.equals(".") || s.equals("..") || s.endsWith(".") || s.endsWith(" ")) return false;
            try {
                if (utf8Length(s) > 200) return false;
            } catch (IOException e) {
                return false;
            }
            for (char c : s.toCharArray())
                if (c < 0x20 || c == 0x7f || "\\:*?\"<>|".indexOf(c) >= 0) return false;
            if (s.matches("(?i)(con|prn|aux|nul|com[1-9]|lpt[1-9])(\\..*)?")) return false;
        }
        return true;
    }

    /** Turns any single local file name into a valid path segment. */
    public static String safeName(String name) {
        StringBuilder b = new StringBuilder();
        for (char c : name.toCharArray()) b.append(c < 0x20 || c == 0x7f || "\\/:*?\"<>|".indexOf(c) >= 0 ? '_' : c);
        String s = b.toString();
        if (s.length() > 60) {
            int dot = s.lastIndexOf('.');
            String ext = dot > 0 && s.length() - dot <= 12 ? s.substring(dot) : "";
            int cut = 60 - ext.length();
            if (Character.isHighSurrogate(s.charAt(cut - 1))) cut--;
            s = s.substring(0, cut) + ext;
        }
        // trim after truncating, which can expose a trailing dot or space
        while (s.endsWith(".") || s.endsWith(" ")) s = s.substring(0, s.length() - 1);
        if (s.isEmpty()) return "file";
        return validPath(s) ? s : "_" + s;
    }
}
