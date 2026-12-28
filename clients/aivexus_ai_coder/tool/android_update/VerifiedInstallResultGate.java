package dev.aivexus.aivexus_ai_coder;

/**
 * Offline one-operation contract for a future Android PackageInstaller callback
 * adapter. NOT an Android receiver, installer, permission or production OTA.
 * A future native host must authenticate the exact private callback endpoint,
 * bind its session and secret opaque nonce, enforce normal OS approval, keep
 * exclusive session ownership and independently qualify process-death recovery.
 * This in-memory object cannot certify an install after its owner process dies.
 * All calls are serialized by the owning UI/adapter thread.
 */
final class VerifiedInstallResultGate {
    private static final String APP_ID = "dev.aivexus.aivexus_ai_coder";
    private static final long MAX_BUILD = 2100000000L;

    enum State {
        STAGED, HANDOFF_UNCERTAIN, WAITING_SYSTEM_APPROVAL, VERIFY_INSTALLED,
        INSTALLED_IDENTITY_CONFIRMED, FAILURE_REPORTED, CLOSED_UNCERTAIN, CLOSED_BEFORE_HANDOFF
    }
    // A real authenticated native receiver must map only documented status
    // values. No raw action, Intent, result code, or data crosses this helper.
    enum CallbackStatus { PENDING_USER_ACTION, SUCCESS_REPORTED, FAILURE_REPORTED, UNKNOWN }
    enum Decision { REJECT, SHOW_SYSTEM_APPROVAL_ONCE, CHECK_INSTALLED_IDENTITY, HOLD }
    enum CloseDisposition { MAY_ABANDON_UNCOMMITTED_SESSION, DO_NOT_ASSUME_ABANDON_SAFE }

    record Identity(String applicationId, String versionName, long build, String signerSha256) {
        boolean valid() {
            return APP_ID.equals(applicationId) && versionName != null &&
                versionName.matches("[0-9]{1,4}\\.[0-9]{1,4}\\.[0-9]{1,4}(-beta\\.[0-9]{1,4})?") &&
                build > 0 && build <= MAX_BUILD && signerSha256 != null &&
                signerSha256.matches("[0-9a-f]{64}");
        }
    }

    private final int session;
    private final String nonce;
    private final Identity predecessor, successor;
    private final VerifiedApkSessionStager.Receipt receipt;
    private State state = State.STAGED;

    // The existing coordinator remains responsible for semantic version
    // ordering/trusted signer policy and native inspection. The host supplies
    // the already accepted identities and stager receipt; no new authority.
    VerifiedInstallResultGate(int session, String nonce,
        Identity predecessor, Identity successor, VerifiedApkSessionStager.Receipt receipt) {
        if (session < 0 || nonce == null || !nonce.matches("[0-9a-f]{32,64}") ||
            predecessor == null || successor == null || !predecessor.valid() ||
            !successor.valid() || successor.build <= predecessor.build ||
            !predecessor.signerSha256.equals(successor.signerSha256) ||
            receipt == null || receipt.sizeBytes <= 0 ||
            receipt.sizeBytes > VerifiedApkSessionStager.MAX_BYTES ||
            !receipt.sha256.matches("[0-9a-f]{64}")) {
            throw new IllegalArgumentException("Invalid accepted install operation");
        }
        this.session = session;
        this.nonce = nonce;
        this.predecessor = predecessor;
        this.successor = successor;
        this.receipt = receipt;
    }

    State state() { return state; }

    // Reserve BEFORE an actual OS handoff. Even a thrown/unknown native call
    // cannot permit automatic resubmission or assume that abandoning is safe.
    boolean reserveHandoff(boolean ownerConfirmed, Identity freshInstalled,
            VerifiedApkSessionStager.Receipt exactReceipt) {
        if (state != State.STAGED || !ownerConfirmed || !predecessor.equals(freshInstalled) ||
            receipt != exactReceipt) return false;
        state = State.HANDOFF_UNCERTAIN;
        return true;
    }

    Decision callback(int callbackSession, String callbackNonce, CallbackStatus status) {
        if (callbackSession != session || !nonce.equals(callbackNonce) || status == null ||
            (state != State.HANDOFF_UNCERTAIN && state != State.WAITING_SYSTEM_APPROVAL)) {
            return Decision.REJECT;
        }
        switch (status) {
            case PENDING_USER_ACTION:
                if (state != State.HANDOFF_UNCERTAIN) return Decision.REJECT;
                state = State.WAITING_SYSTEM_APPROVAL;
                return Decision.SHOW_SYSTEM_APPROVAL_ONCE;
            case SUCCESS_REPORTED:
                state = State.VERIFY_INSTALLED;
                return Decision.CHECK_INSTALLED_IDENTITY;
            case FAILURE_REPORTED:
                state = State.FAILURE_REPORTED;
                return Decision.HOLD;
            case UNKNOWN:
                // Unknown status never implies success or a safe cleanup.
                state = State.CLOSED_UNCERTAIN;
                return Decision.HOLD;
            default:
                return Decision.REJECT;
        }
    }

    // A reported success is NOT an installed version. Check a fresh native
    // PackageManager identity through the existing trusted inspection contract.
    // A mismatch or unavailable read leaves the outcome unconfirmed; do not
    // retry automatically, advance version or release native authority.
    boolean confirmInstalledIdentity(Identity observed) {
        if (state != State.VERIFY_INSTALLED) return false;
        if (!successor.equals(observed)) {
            state = State.CLOSED_UNCERTAIN;
            return false;
        }
        state = State.INSTALLED_IDENTITY_CONFIRMED;
        return true;
    }

    CloseDisposition close() {
        if (state == State.STAGED) {
            state = State.CLOSED_BEFORE_HANDOFF;
            return CloseDisposition.MAY_ABANDON_UNCOMMITTED_SESSION;
        }
        if (state == State.CLOSED_BEFORE_HANDOFF)
            return CloseDisposition.MAY_ABANDON_UNCOMMITTED_SESSION;
        // Never translate a close, timeout, failure callback or process loss
        // into verified OS cleanup. The future native host must reconcile.
        state = State.CLOSED_UNCERTAIN;
        return CloseDisposition.DO_NOT_ASSUME_ABANDON_SAFE;
    }
}
