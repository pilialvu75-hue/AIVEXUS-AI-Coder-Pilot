package dev.aivexus.aivexus_ai_coder;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Actual JVM tests of staging protocol; no Android session or install occurs. */
public final class VerifiedApkSessionStagerTest {
    private static int cases;
    private static final byte[] EXACT = new byte[100_001];
    static {
        for (int i = 0; i < EXACT.length; ++i) EXACT[i] = (byte) (i * 17 + 3);
    }

    private static void require(boolean value) {
        if (!value) throw new AssertionError("APK staging invariant");
    }

    private static final class Session implements VerifiedApkSessionStager.SessionAccess {
        final ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        int opened, synced, closed, reads, abandoned;
        long declared;
        boolean failSync, failClose, failRead, failReadClose, failAbandon,
                alterReadback, shortReadback, longReadback;
        Runnable onWrite = () -> {};
        Runnable onRead = () -> {};
        Runnable onSync = () -> {};

        @Override public OutputStream openWrite(String name, long offset, long length) {
            require(VerifiedApkSessionStager.APK_NAME.equals(name) && offset == 0);
            opened++;
            declared = length;
            return new OutputStream() {
                @Override public void write(int val) {
                    bytes.write(val);
                    onWrite.run();
                }
                @Override public void write(byte[] buf, int offset, int n) {
                    bytes.write(buf, offset, n);
                    require(bytes.size() <= declared);
                    onWrite.run();
                }
                @Override public void close() throws IOException {
                    closed++;
                    if (failClose) throw new IOException("synthetic close failure");
                }
            };
        }
        @Override public void fsync(OutputStream out) throws IOException {
            require(opened == 1 && closed == 0 && bytes.size() == declared);
            synced++;
            onSync.run();
            if (failSync) throw new IOException("synthetic sync failure");
        }
        @Override public InputStream openRead(String name) throws IOException {
            require(VerifiedApkSessionStager.APK_NAME.equals(name));
            require(synced == 1 && closed == 1 && abandoned == 0);
            reads++;
            if (failRead) throw new IOException("synthetic open read failure");
            byte[] copy = bytes.toByteArray();
            if (alterReadback) copy[31] ^= 1;
            if (shortReadback) copy = Arrays.copyOf(copy, copy.length - 1);
            if (longReadback) copy = Arrays.copyOf(copy, copy.length + 1);
            final byte[] staged = copy;
            return new InputStream() {
                private final ByteArrayInputStream in = new ByteArrayInputStream(staged);
                @Override public int read(byte[] b, int off, int len) {
                    onRead.run();
                    return in.read(b, off, len);
                }
                @Override public int read() {
                    onRead.run();
                    return in.read();
                }
                @Override public void close() throws IOException {
                    if (failReadClose) throw new IOException("synthetic read close failure");
                }
            };
        }
        @Override public void abandon() throws IOException {
            abandoned++;
            if (failAbandon) throw new IOException("synthetic abandon failure");
        }
    }

    private static String hash(byte[] bytes) throws Exception {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
    }

    private static VerifiedApkSessionStager.Receipt stage(Session s, byte[] input,
            long size, String digest, BooleanSupplier cancelled) throws IOException {
        return VerifiedApkSessionStager.stage(() -> new ByteArrayInputStream(input),
            s, size, digest, cancelled);
    }

    private static void reject(Session s, byte[] input, long size, String digest,
            BooleanSupplier cancelled) throws IOException {
        try {
            stage(s, input, size, digest, cancelled);
            throw new AssertionError("Unexpected staging receipt");
        } catch (IOException expected) {
            require(s.abandoned == 1);
            if (s.failAbandon) require(expected.getSuppressed().length == 1);
        }
        cases++;
    }

    public static void main(String[] args) throws Exception {
        final String sha = hash(EXACT);
        final BooleanSupplier active = () -> false;
        Session s = new Session();
        final var receipt = stage(s, EXACT, EXACT.length, sha, active);
        require(receipt.sizeBytes == EXACT.length && receipt.sha256.equals(sha));
        require(s.opened == 1 && s.synced == 1 && s.closed == 1 &&
            s.reads == 1 && s.abandoned == 0 && Arrays.equals(EXACT, s.bytes.toByteArray()));
        // Qualification owner explicitly abandons success; helper has no commit API.
        s.abandon();
        cases++;

        s = new Session(); reject(s, EXACT, 0, sha, active); require(s.opened == 0);
        s = new Session(); reject(s, EXACT, VerifiedApkSessionStager.MAX_BYTES + 1, sha, active);
        require(s.opened == 0);
        s = new Session(); reject(s, EXACT, EXACT.length, sha.toUpperCase(), active);
        require(s.opened == 0);
        s = new Session(); reject(s, EXACT, EXACT.length, "g".repeat(64), active);
        require(s.opened == 0);
        s = new Session(); reject(s, EXACT, EXACT.length, sha, () -> true); require(s.opened == 0);
        byte[] changed = EXACT.clone(); changed[42] ^= 1;
        s = new Session(); reject(s, changed, EXACT.length, sha, active); require(s.synced == 0);
        s = new Session(); reject(s, Arrays.copyOf(EXACT, EXACT.length - 1), EXACT.length, sha, active);
        require(s.reads == 0);
        s = new Session(); reject(s, Arrays.copyOf(EXACT, EXACT.length + 1), EXACT.length, sha, active);
        require(s.bytes.size() == EXACT.length && s.synced == 0);
        s = new Session(); s.failSync = true; reject(s, EXACT, EXACT.length, sha, active); require(s.reads == 0);
        s = new Session(); s.failClose = true; reject(s, EXACT, EXACT.length, sha, active); require(s.reads == 0);
        s = new Session(); s.failRead = true; reject(s, EXACT, EXACT.length, sha, active);
        s = new Session(); s.failReadClose = true; reject(s, EXACT, EXACT.length, sha, active);
        s = new Session(); s.alterReadback = true; reject(s, EXACT, EXACT.length, sha, active);
        s = new Session(); s.shortReadback = true; reject(s, EXACT, EXACT.length, sha, active);
        s = new Session(); s.longReadback = true; reject(s, EXACT, EXACT.length, sha, active);

        final AtomicBoolean cancelWrite = new AtomicBoolean();
        s = new Session(); s.onWrite = () -> cancelWrite.set(true);
        reject(s, EXACT, EXACT.length, sha, cancelWrite::get); require(s.synced == 0);
        final AtomicBoolean cancelSync = new AtomicBoolean();
        s = new Session(); s.onSync = () -> cancelSync.set(true);
        reject(s, EXACT, EXACT.length, sha, cancelSync::get); require(s.reads == 0);
        final AtomicBoolean cancelRead = new AtomicBoolean();
        s = new Session(); s.onRead = () -> cancelRead.set(true);
        reject(s, EXACT, EXACT.length, sha, cancelRead::get); require(s.reads == 1);
        s = new Session(); s.failAbandon = true; s.failSync = true;
        reject(s, EXACT, EXACT.length, sha, active);
        s = new Session();
        try {
            VerifiedApkSessionStager.stage(() -> { throw new IOException("source open failed"); },
                s, EXACT.length, sha, active);
            throw new AssertionError("Unexpected source-open receipt");
        } catch (IOException expected) {
            require(s.abandoned == 1 && s.opened == 0);
        }
        cases++;
        s = new Session();
        try {
            VerifiedApkSessionStager.stage(() -> new InputStream() {
                @Override public int read(byte[] b, int off, int len) { return 0; }
                @Override public int read() { return -1; }
            }, s, EXACT.length, sha, active);
            throw new AssertionError("Unexpected zero-read receipt");
        } catch (IOException expected) {
            require(s.abandoned == 1 && s.synced == 0 && s.closed == 1);
        }
        cases++;
        System.out.println("VerifiedApkSessionStager PASS (" + cases + " cases)");
    }
}
