package dev.aivexus.aivexus_ai_coder;

import android.app.Instrumentation;
import android.content.Context;
import android.content.pm.PackageInstaller;
import android.os.Bundle;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.concurrent.TimeUnit;

/**
 * Test-only Android SDK fixture. No production materialization, receiver,
 * permission, install request, or user interaction. Exercise only uncommitted
 * OS staging with synthetic bytes, not a valid APK or a signed package.
 */
public final class PackageInstallerStagingInstrumentation extends Instrumentation {
    private static final String FIXTURE_PACKAGE =
        "dev.aivexus.aivexus_ai_coder.stagingtest";

    @Override public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        start();
    }

    @Override public void onStart() {
        Bundle results = new Bundle();
        try {
            Context context = getTargetContext();
            // The test may never run as the production host or another app.
            if (!FIXTURE_PACKAGE.equals(context.getPackageName())
                    || !FIXTURE_PACKAGE.equals(getContext().getPackageName())) {
                throw new IllegalStateException("Fixture is not self-instrumented");
            }
            PackageInstaller installer = context.getPackageManager().getPackageInstaller();
            byte[] bytes = new byte[32768 + 17];
            for (int i = 0; i < bytes.length; i++) bytes[i] = (byte) (i * 31 + 7);
            String hash = hex(MessageDigest.getInstance("SHA-256").digest(bytes));
            stageAndAbandon(installer, bytes, hash, false);
            String wrongHash = (hash.startsWith("0") ? "1" : "0") + hash.substring(1);
            stageAndAbandon(installer, bytes, wrongHash, true);
            results.putString("result", "PASS: staged readback and rejected digest; both abandoned");
            finish(-1, results);
        } catch (Exception | AssertionError failure) {
            // No raw exception paths, account/device data, or session IDs.
            results.putString("result", "FAIL: " + failure.getClass().getSimpleName());
            finish(0, results);
        }
    }

    private static void stageAndAbandon(PackageInstaller installer, byte[] bytes,
            String hash, boolean reject) throws Exception {
        PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppPackageName(FIXTURE_PACKAGE);
        params.setSize(bytes.length);
        // No privileged identity, flags, settings, or permissions. A platform
        // denial must fail the fixture, not be turned into a successful test.
        int id = installer.createSession(params);
        boolean abandoned = false;
        try (PackageInstaller.Session session = installer.openSession(id)) {
            SessionAdapter access = new SessionAdapter(session);
            try {
                VerifiedApkSessionStager.Receipt receipt =
                    VerifiedApkSessionStager.stage(() -> new ByteArrayInputStream(bytes),
                        access, bytes.length, hash, () -> false);
                if (reject || receipt.sizeBytes != bytes.length || !hash.equals(receipt.sha256))
                    throw new AssertionError("Unexpected staging receipt");
            } catch (IOException failure) {
                // A denied create/open/write/read is not the expected digest failure.
                if (!reject || !"Accepted APK source digest mismatch".equals(failure.getMessage())
                        || !access.abandoned || failure.getSuppressed().length != 0) throw failure;
            } finally {
                // Even success immediately destroys only this fresh session.
                if (!access.abandoned) access.abandon();
                abandoned = access.abandoned;
            }
        } finally {
            // Handles openSession failure and reported failure during cleanup.
            // Never attempts to abandon any session not returned by createSession.
            if (!abandoned) installer.abandonSession(id);
        }
        // Session removal is asynchronous on some OS builds; wait a bounded
        // interval for this exact ID only. No retries of the staging itself.
        long until = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
        while (installer.getSessionInfo(id) != null && System.nanoTime() < until)
            Thread.sleep(25L);
        if (installer.getSessionInfo(id) != null)
            throw new AssertionError("Own staging session still visible after abandonment");
    }

    private static final class SessionAdapter implements VerifiedApkSessionStager.SessionAccess {
        private final PackageInstaller.Session session;
        private boolean abandoned;
        SessionAdapter(PackageInstaller.Session session) { this.session = session; }
        @Override public OutputStream openWrite(String name, long offset, long length)
                throws IOException { return session.openWrite(name, offset, length); }
        @Override public void fsync(OutputStream out) throws IOException { session.fsync(out); }
        @Override public InputStream openRead(String name) throws IOException { return session.openRead(name); }
        @Override public void abandon() {
            if (!abandoned) {
                session.abandon();
                abandoned = true;
            }
        }
    }

    private static String hex(byte[] bytes) {
        StringBuilder out = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            out.append(Character.forDigit((b & 255) >>> 4, 16));
            out.append(Character.forDigit(b & 15, 16));
        }
        return out.toString();
    }
}
