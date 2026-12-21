// Generates ios/DialerTests/vectors.json with the Android app's crypto (same JCA calls as Crypto.kt)
// and OTP rules (same regexes as Otp.kt), so the iPhone's Swift tests prove both sides agree.
// Run: java ios/tools/GenVectors.java ios/DialerTests/vectors.json
import java.io.FileOutputStream;
import java.math.BigInteger;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.interfaces.ECPrivateKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.X509EncodedKeySpec;
import java.util.*;
import java.util.regex.*;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

public class GenVectors {
    static byte[] cat(byte[]... parts) {
        int n = 0; for (byte[] p : parts) n += p.length;
        byte[] out = new byte[n]; int i = 0;
        for (byte[] p : parts) { System.arraycopy(p, 0, out, i, p.length); i += p.length; }
        return out;
    }
    static byte[] sha256(byte[]... parts) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        for (byte[] p : parts) md.update(p);
        return md.digest();
    }
    static byte[] hmac(byte[] key, byte[]... parts) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        for (byte[] p : parts) mac.update(p);
        return mac.doFinal();
    }
    static byte[] u(String s) { return s.getBytes(StandardCharsets.UTF_8); }
    static String b64(byte[] b) { return Base64.getEncoder().encodeToString(b); }
    static String q(String s) {
        StringBuilder sb = new StringBuilder("\"");
        for (char c : s.toCharArray()) {
            if (c == '"' || c == '\\') sb.append('\\').append(c);
            else if (c < 0x20 || c > 0x7e) sb.append(String.format("\\u%04x", (int) c));
            else sb.append(c);
        }
        return sb.append('"').toString();
    }

    // ---- Otp.kt, line for line ----
    static final Pattern KEYWORD = Pattern.compile("(?i)(otp|code|verif|pin\\b|password|passcode|one[- ]time|\u06a9\u0648\u0688|token)");
    static final Pattern NUMBER = Pattern.compile("(?<![\\d+])(\\d{4,8})(?![\\d])");
    static final Pattern DASHED = Pattern.compile("(?<![\\d])(\\d{3})[- ](\\d{3})(?![\\d])");

    static String otp(String body) {
        Matcher km = KEYWORD.matcher(body);
        if (!km.find()) return null;
        int k = km.start();
        String best = null; int bestDist = Integer.MAX_VALUE;
        Matcher nm = NUMBER.matcher(body);
        while (nm.find()) {
            String v = nm.group(1); int at = nm.start();
            String before = body.substring(Math.max(0, at - 4), at).toLowerCase();
            if (before.contains("rs") || before.contains("pkr") || before.contains("$")) continue;
            if (v.length() == 4 && v.startsWith("20") && Integer.parseInt(v) >= 2000 && Integer.parseInt(v) <= 2099) continue;
            int d = Math.abs(at - k);
            if (d < bestDist) { bestDist = d; best = v; }
        }
        if (best != null) return best;
        Matcher dm = DASHED.matcher(body);
        return dm.find() ? dm.group(1) + dm.group(2) : null;
    }

    public static void main(String[] args) throws Exception {
        KeyPairGenerator g = KeyPairGenerator.getInstance("EC");
        g.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair host = g.generateKeyPair(), ctrl = g.generateKeyPair();
        byte[] hostPub = host.getPublic().getEncoded(), ctrlPub = ctrl.getPublic().getEncoded();

        // Controller's private scalar, 32 bytes big-endian (CryptoKit rawRepresentation).
        byte[] s = ((ECPrivateKey) ctrl.getPrivate()).getS().toByteArray();
        byte[] ctrlRaw = new byte[32];
        if (s.length > 32) System.arraycopy(s, s.length - 32, ctrlRaw, 0, 32);
        else System.arraycopy(s, 0, ctrlRaw, 32 - s.length, s.length);

        // Host side of ECDH, exactly like Crypto.ecdh(host private, controller public).
        KeyAgreement ka = KeyAgreement.getInstance("ECDH");
        ka.init(host.getPrivate());
        ka.doPhase(KeyFactory.getInstance("EC").generatePublic(new X509EncodedKeySpec(ctrlPub)), true);
        byte[] secret = ka.generateSecret();

        byte[] key = sha256(u("BTCR-key-v1"), secret, hostPub, ctrlPub);
        byte[] h = sha256(u("BTCR-code-v1"), secret, hostPub, ctrlPub);
        int v = (ByteBuffer.wrap(h).getInt() & 0x7fffffff) % 1_000_000;
        String code = String.format("%03d %03d", v / 1000, v % 1000);

        byte[] hn = new byte[16], cn = new byte[16];
        SecureRandom r = new SecureRandom(); r.nextBytes(hn); r.nextBytes(cn);
        byte[] authC = hmac(key, u("C"), hn, cn), authH = hmac(key, u("H"), hn, cn), session = hmac(key, u("S"), hn, cn);
        String body = "{\"t\":\"sms_in\",\"body\":\"Salam! \u06a9\u0648\u0688 1234 \u2713\"}";
        byte[] frameH = hmac(session, u("H"), u("7"), u(body));
        byte[] frameC = hmac(session, u("C"), u("1"), u(body));

        String[] samples = {
            "Your OTP is 482913. Do not share it.",
            "Use code 7731 to sign in",
            "G-583920 is your Google verification code.",
            "Your verification code: 123-456",
            "Rs 1500 debited. OTP 9087 for txn",
            "Your PIN 2024 expires in 2025, code 5521",
            "Meet at 5pm, call 03001234567",
            "Apka \u06a9\u0648\u0688 4455 hai",
            "Password reset token 99887766",
            "One-time passcode 220011 valid 5 min",
        };

        StringBuilder sb = new StringBuilder("{\n");
        sb.append("  \"hostPub\": ").append(q(b64(hostPub))).append(",\n");
        sb.append("  \"ctrlPub\": ").append(q(b64(ctrlPub))).append(",\n");
        sb.append("  \"ctrlPrivRaw\": ").append(q(b64(ctrlRaw))).append(",\n");
        sb.append("  \"secret\": ").append(q(b64(secret))).append(",\n");
        sb.append("  \"pairingKey\": ").append(q(b64(key))).append(",\n");
        sb.append("  \"pairingCode\": ").append(q(code)).append(",\n");
        sb.append("  \"hn\": ").append(q(b64(hn))).append(",\n");
        sb.append("  \"cn\": ").append(q(b64(cn))).append(",\n");
        sb.append("  \"authC\": ").append(q(b64(authC))).append(",\n");
        sb.append("  \"authH\": ").append(q(b64(authH))).append(",\n");
        sb.append("  \"session\": ").append(q(b64(session))).append(",\n");
        sb.append("  \"frameBody\": ").append(q(body)).append(",\n");
        sb.append("  \"frameH7\": ").append(q(b64(frameH))).append(",\n");
        sb.append("  \"frameC1\": ").append(q(b64(frameC))).append(",\n");
        sb.append("  \"otp\": [\n");
        for (int i = 0; i < samples.length; i++) {
            String o = otp(samples[i]);
            sb.append("    {\"text\": ").append(q(samples[i])).append(", \"code\": ").append(o == null ? "null" : q(o)).append("}")
              .append(i < samples.length - 1 ? ",\n" : "\n");
        }
        sb.append("  ]\n}\n");
        try (FileOutputStream f = new FileOutputStream(args[0])) { f.write(u(sb.toString())); }
        System.out.println("pairing code " + code);
    }
}
