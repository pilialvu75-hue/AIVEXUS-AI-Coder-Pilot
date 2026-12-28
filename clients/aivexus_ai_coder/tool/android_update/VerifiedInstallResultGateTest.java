package dev.aivexus.aivexus_ai_coder;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.util.HexFormat;

/** Actual JVM-only transition fixtures, no Android/API/signing or installer. */
public final class VerifiedInstallResultGateTest {
    private static final String APP = "dev.aivexus.aivexus_ai_coder";
    private static final String SIGNER = "a".repeat(64), NONCE = "c".repeat(32);
    private static final int ID = 7;
    private static final VerifiedInstallResultGate.Identity OLD =
        new VerifiedInstallResultGate.Identity(APP, "0.1.1-beta.1", 2, SIGNER);
    private static final VerifiedInstallResultGate.Identity NEXT =
        new VerifiedInstallResultGate.Identity(APP, "0.1.2-beta.1", 3, SIGNER);
    private static int cases;
    private static void require(boolean actual) {
        if (!actual) throw new AssertionError("install result gate invariant");
        cases++;
    }
    private static VerifiedApkSessionStager.Receipt fixture() throws Exception {
        byte[] bytes = {1, 2, 3};
        String hash = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        ByteArrayOutputStream saved = new ByteArrayOutputStream();
        return VerifiedApkSessionStager.stage(() -> new ByteArrayInputStream(bytes),
            new VerifiedApkSessionStager.SessionAccess() {
                public OutputStream openWrite(String n, long o, long l) { return saved; }
                public void fsync(OutputStream out) {}
                public InputStream openRead(String n) { return new ByteArrayInputStream(saved.toByteArray()); }
                public void abandon() { throw new AssertionError("synthetic unexpected abandon"); }
            }, bytes.length, hash, () -> false);
    }
    private static VerifiedInstallResultGate gate(VerifiedApkSessionStager.Receipt receipt) {
        return new VerifiedInstallResultGate(ID, NONCE, OLD, NEXT, receipt);
    }
    private static void rejects(Runnable action) {
        try { action.run(); throw new AssertionError("invalid operation accepted"); }
        catch (IllegalArgumentException expected) { cases++; }
    }
    public static void main(String[] args) throws Exception {
        var receipt = fixture(); var other = fixture();
        var g = gate(receipt);
        var pending = VerifiedInstallResultGate.CallbackStatus.PENDING_USER_ACTION;
        var success = VerifiedInstallResultGate.CallbackStatus.SUCCESS_REPORTED;
        var failed = VerifiedInstallResultGate.CallbackStatus.FAILURE_REPORTED;
        var unknown = VerifiedInstallResultGate.CallbackStatus.UNKNOWN;
        var reject = VerifiedInstallResultGate.Decision.REJECT;
        var hold = VerifiedInstallResultGate.Decision.HOLD;
        rejects(() -> new VerifiedInstallResultGate(-1, NONCE, OLD, NEXT, receipt));
        rejects(() -> new VerifiedInstallResultGate(ID, "", OLD, NEXT, receipt));
        rejects(() -> new VerifiedInstallResultGate(ID, NONCE, NEXT, OLD, receipt));
        rejects(() -> new VerifiedInstallResultGate(ID, NONCE, OLD,
            new VerifiedInstallResultGate.Identity(APP,"0.1.2-beta.1",3,"b".repeat(64)),receipt));
        rejects(() -> new VerifiedInstallResultGate(ID, NONCE, OLD,
            new VerifiedInstallResultGate.Identity("other.app","0.1.2-beta.1",3,SIGNER),receipt));
        rejects(() -> new VerifiedInstallResultGate(ID, NONCE, OLD, NEXT, null));
        require(g.callback(ID,NONCE,success)==reject);
        require(!g.confirmInstalledIdentity(NEXT));
        require(!g.reserveHandoff(false,OLD,receipt));
        require(!g.reserveHandoff(true,NEXT,receipt));
        require(!g.reserveHandoff(true,null,receipt));
        require(!g.reserveHandoff(true,OLD,other));
        require(g.reserveHandoff(true,OLD,receipt));
        require(!g.reserveHandoff(true,OLD,receipt));
        require(g.callback(ID+1,NONCE,success)==reject);
        require(g.callback(ID,"d".repeat(32),success)==reject);
        require(g.callback(ID,NONCE,null)==reject);
        require(g.callback(ID,NONCE,pending)==VerifiedInstallResultGate.Decision.SHOW_SYSTEM_APPROVAL_ONCE);
        require(g.callback(ID,NONCE,pending)==reject);
        require(!g.confirmInstalledIdentity(NEXT));
        require(g.callback(ID,NONCE,success)==VerifiedInstallResultGate.Decision.CHECK_INSTALLED_IDENTITY);
        require(g.state()==VerifiedInstallResultGate.State.VERIFY_INSTALLED);
        require(g.callback(ID,NONCE,success)==reject);
        require(g.confirmInstalledIdentity(NEXT));
        require(!g.confirmInstalledIdentity(NEXT));
        require(g.close()==VerifiedInstallResultGate.CloseDisposition.DO_NOT_ASSUME_ABANDON_SAFE);

        g=gate(receipt); require(g.reserveHandoff(true,OLD,receipt));
        require(g.callback(ID,NONCE,success)==VerifiedInstallResultGate.Decision.CHECK_INSTALLED_IDENTITY);
        require(!g.confirmInstalledIdentity(OLD));
        require(!g.confirmInstalledIdentity(NEXT));
        require(g.state()==VerifiedInstallResultGate.State.CLOSED_UNCERTAIN);
        g=gate(receipt); require(g.reserveHandoff(true,OLD,receipt));
        require(g.callback(ID,NONCE,pending)==VerifiedInstallResultGate.Decision.SHOW_SYSTEM_APPROVAL_ONCE);
        require(g.callback(ID,NONCE,failed)==hold);
        require(!g.confirmInstalledIdentity(NEXT));
        require(g.callback(ID,NONCE,success)==reject);
        require(g.close()==VerifiedInstallResultGate.CloseDisposition.DO_NOT_ASSUME_ABANDON_SAFE);
        g=gate(receipt); require(g.reserveHandoff(true,OLD,receipt));
        require(g.callback(ID,NONCE,unknown)==hold);
        require(g.close()==VerifiedInstallResultGate.CloseDisposition.DO_NOT_ASSUME_ABANDON_SAFE);
        require(g.callback(ID,NONCE,success)==reject);
        g=gate(receipt); require(g.close()==VerifiedInstallResultGate.CloseDisposition.MAY_ABANDON_UNCOMMITTED_SESSION);
        require(!g.reserveHandoff(true,OLD,receipt));
        require(g.close()==VerifiedInstallResultGate.CloseDisposition.MAY_ABANDON_UNCOMMITTED_SESSION);
        g=gate(receipt); require(g.reserveHandoff(true,OLD,receipt));
        require(g.close()==VerifiedInstallResultGate.CloseDisposition.DO_NOT_ASSUME_ABANDON_SAFE);
        require(g.callback(ID,NONCE,success)==reject);
        System.out.println("VerifiedInstallResultGate PASS ("+cases+" assertions)");
    }
}
