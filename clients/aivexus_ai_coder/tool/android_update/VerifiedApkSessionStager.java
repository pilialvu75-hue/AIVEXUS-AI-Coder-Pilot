package dev.aivexus.aivexus_ai_coder;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Objects;
import java.util.function.BooleanSupplier;

/**
 * Staging-only protocol for a future PackageInstaller.Session adapter.
 * The current native updater remains disabled. There is deliberately no commit,
 * installer Intent, permission request or lifecycle success in this interface.
 *
 * The caller owns an exclusively held, newly created OS session and must
 * abandon it after qualification unless a separately verified installer
 * lifecycle explicitly accepts it. A receipt proves bytes, not signer,
 * package identity, predecessor freshness, user consent, or installation.
 */
final class VerifiedApkSessionStager {
    static final long MAX_BYTES = 256L * 1024L * 1024L;
    static final String APK_NAME = "base.apk";
    private static final int BUFFER_BYTES = 32768;

    interface Source {
        InputStream open() throws IOException;
    }

    interface SessionAccess {
        OutputStream openWrite(String name, long offset, long length) throws IOException;
        void fsync(OutputStream out) throws IOException;
        InputStream openRead(String name) throws IOException;
        void abandon() throws IOException;
    }

    static final class Receipt {
        final long sizeBytes;
        final String sha256;

        private Receipt(long sizeBytes, String sha256) {
            this.sizeBytes = sizeBytes;
            this.sha256 = sha256;
        }
    }

    private VerifiedApkSessionStager() {}

    /**
     * Copy exactly the accepted artifact into the OS session, fsync before
     * closing writes, then hash the staged bytes through Session.openRead.
     * Any invalid input, changed source, malformed short/long stream, failed
     * fsync/close/readback, cancellation or error abandons the session.
     *
     * Cancellation checks cannot interrupt a blocking OS call. The same worker
     * retains ownership until the actual call returns; never time out and
     * abandon while another writer might still be running.
     */
    static Receipt stage(Source source, SessionAccess session,
                         long expectedBytes, String expectedSha256,
                         BooleanSupplier cancelled) throws IOException {
        Objects.requireNonNull(session, "session");
        try {
            Objects.requireNonNull(source, "source");
            Objects.requireNonNull(cancelled, "cancelled");
            if (expectedBytes < 1 || expectedBytes > MAX_BYTES ||
                    expectedSha256 == null || !expectedSha256.matches("[0-9a-f]{64}")) {
                throw new IOException("Invalid accepted artifact metadata");
            }
            final byte[] acceptedDigest = decodeSha256(expectedSha256);
            checkCancelled(cancelled);
            final byte[] sourceDigest;
            try (InputStream in = Objects.requireNonNull(source.open(), "source stream");
                 OutputStream out = Objects.requireNonNull(
                     session.openWrite(APK_NAME, 0, expectedBytes), "session writer")) {
                sourceDigest = digestExact(in, out, expectedBytes, cancelled);
                if (!MessageDigest.isEqual(sourceDigest, acceptedDigest)) {
                    throw new IOException("Accepted APK source digest mismatch");
                }
                checkCancelled(cancelled);
                session.fsync(out);
                checkCancelled(cancelled);
            }
            checkCancelled(cancelled);
            final byte[] stagedDigest;
            try (InputStream staged = Objects.requireNonNull(
                     session.openRead(APK_NAME), "session reader")) {
                stagedDigest = digestExact(staged, null, expectedBytes, cancelled);
            }
            if (!MessageDigest.isEqual(stagedDigest, acceptedDigest)) {
                throw new IOException("OS session APK digest mismatch");
            }
            checkCancelled(cancelled);
            return new Receipt(expectedBytes, expectedSha256);
        } catch (IOException | RuntimeException | Error failure) {
            try {
                session.abandon();
            } catch (IOException | RuntimeException | Error cleanup) {
                if (cleanup != failure) failure.addSuppressed(cleanup);
            }
            throw failure;
        }
    }

    private static void checkCancelled(BooleanSupplier cancelled) throws IOException {
        if (cancelled.getAsBoolean()) throw new IOException("APK staging cancelled");
    }

    private static byte[] digestExact(InputStream in, OutputStream out,
                                      long expectedBytes, BooleanSupplier cancelled)
            throws IOException {
        final MessageDigest digest = newSha256();
        final byte[] buffer = new byte[BUFFER_BYTES];
        long count = 0;
        while (count < expectedBytes) {
            checkCancelled(cancelled);
            final int limit = (int) Math.min(buffer.length, expectedBytes - count);
            final int n = in.read(buffer, 0, limit);
            checkCancelled(cancelled);
            if (n <= 0 || n > limit) throw new IOException("APK stream truncated or invalid");
            digest.update(buffer, 0, n);
            if (out != null) {
                out.write(buffer, 0, n);
                checkCancelled(cancelled);
            }
            count += n;
        }
        checkCancelled(cancelled);
        // Read at most one extra byte. No oversized stream can extend the
        // accepted length or be written beyond the declared session bounds.
        if (in.read() != -1) throw new IOException("APK stream exceeds accepted size");
        checkCancelled(cancelled);
        return digest.digest();
    }

    private static MessageDigest newSha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException unavailable) {
            throw new IllegalStateException("SHA-256 unavailable", unavailable);
        }
    }

    private static byte[] decodeSha256(String value) {
        final byte[] bytes = new byte[32];
        for (int i = 0; i < bytes.length; i++) {
            bytes[i] = (byte) ((Character.digit(value.charAt(i * 2), 16) << 4)
                | Character.digit(value.charAt(i * 2 + 1), 16));
        }
        return bytes;
    }
}
