package com.mux.airshare.astp;

import java.io.IOException;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Minimal JSON for ASTP control messages (keeps the core free of dependencies on Android and desktop). */
public final class Json {
    private static final int MAX_DEPTH = 8;
    private final String s;
    private int i;

    private Json(String s) { this.s = s; }

    public static Map<String, Object> obj(Object... kv) {
        Map<String, Object> m = new LinkedHashMap<>();
        for (int k = 0; k < kv.length; k += 2) m.put((String) kv[k], kv[k + 1]);
        return m;
    }

    public static String write(Object v) {
        StringBuilder b = new StringBuilder();
        write(b, v);
        return b.toString();
    }

    private static void write(StringBuilder b, Object v) {
        if (v == null) b.append("null");
        else if (v instanceof String) {
            b.append('"');
            for (char c : ((String) v).toCharArray()) {
                if (c == '"' || c == '\\') b.append('\\').append(c);
                else if (c < 0x20) b.append(String.format("\\u%04x", (int) c));
                else b.append(c);
            }
            b.append('"');
        } else if (v instanceof Map) {
            b.append('{');
            String sep = "";
            for (Map.Entry<?, ?> e : ((Map<?, ?>) v).entrySet()) {
                b.append(sep);
                write(b, e.getKey());
                b.append(':');
                write(b, e.getValue());
                sep = ",";
            }
            b.append('}');
        } else if (v instanceof List) {
            b.append('[');
            String sep = "";
            for (Object o : (List<?>) v) {
                b.append(sep);
                write(b, o);
                sep = ",";
            }
            b.append(']');
        } else b.append(v);
    }

    public static Map<String, Object> parseObject(String text) throws IOException {
        try {
            Json p = new Json(text);
            Object v = p.value(0);
            p.ws();
            if (p.i != p.s.length() || !(v instanceof Map)) throw new IOException("bad JSON");
            @SuppressWarnings("unchecked") Map<String, Object> m = (Map<String, Object>) v;
            return m;
        } catch (IndexOutOfBoundsException | NumberFormatException e) {
            throw new IOException("bad JSON", e);
        }
    }

    private void ws() {
        while (i < s.length() && " \t\r\n".indexOf(s.charAt(i)) >= 0) i++;
    }

    private char next() {
        ws();
        return s.charAt(i++);
    }

    private Object value(int depth) throws IOException {
        if (depth > MAX_DEPTH) throw new IOException("JSON too deep");
        char c = next();
        if (c == '"') return string();
        if (c == '{') {
            Map<String, Object> m = new LinkedHashMap<>();
            if (next() == '}') return m;
            i--;
            do {
                if (next() != '"') throw new IOException("bad JSON key");
                String k = string();
                if (next() != ':') throw new IOException("bad JSON");
                m.put(k, value(depth + 1));
                c = next();
            } while (c == ',');
            if (c != '}') throw new IOException("bad JSON object");
            return m;
        }
        if (c == '[') {
            List<Object> l = new ArrayList<>();
            if (next() == ']') return l;
            i--;
            do {
                l.add(value(depth + 1));
                c = next();
            } while (c == ',');
            if (c != ']') throw new IOException("bad JSON array");
            return l;
        }
        i--;
        if (s.startsWith("true", i)) { i += 4; return Boolean.TRUE; }
        if (s.startsWith("false", i)) { i += 5; return Boolean.FALSE; }
        if (s.startsWith("null", i)) { i += 4; return null; }
        int from = i;
        while (i < s.length() && "-+.eE0123456789".indexOf(s.charAt(i)) >= 0) i++;
        String n = s.substring(from, i);
        if (n.indexOf('.') >= 0 || n.indexOf('e') >= 0 || n.indexOf('E') >= 0) return Double.parseDouble(n);
        return Long.parseLong(n);
    }

    private String string() throws IOException {
        StringBuilder b = new StringBuilder();
        while (true) {
            char c = s.charAt(i++);
            if (c == '"') return b.toString();
            if (c == '\\') {
                char e = s.charAt(i++);
                switch (e) {
                    case 'n': b.append('\n'); break;
                    case 't': b.append('\t'); break;
                    case 'r': b.append('\r'); break;
                    case 'b': b.append('\b'); break;
                    case 'f': b.append('\f'); break;
                    case 'u': b.append((char) Integer.parseInt(s.substring(i, i + 4), 16)); i += 4; break;
                    case '"': case '\\': case '/': b.append(e); break;
                    default: throw new IOException("bad escape");
                }
            } else b.append(c);
        }
    }
}
