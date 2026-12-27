package dev.aivexus.aivexus_ai_coder;

/** Synthetic JVM-only proof of the exact native adapter admission state. */
public final class VerificationAdmissionTest {
    private static void require(boolean actual) {
        if (!actual) throw new AssertionError("verification admission invariant");
    }

    public static void main(String[] args) {
        VerificationAdmission gate = new VerificationAdmission();

        // One admitted job; stale duplicate completion must not release its slot.
        Long initial = gate.begin();
        require(initial != null);
        require(!gate.finish(initial + 1));
        for (int i = 0; i < 10000; ++i) require(gate.begin() == null);
        require(!gate.finish(initial)); // revoked by the rejected newer requests
        require(!gate.finish(initial)); // duplicate callback is ignored

        Long next = gate.begin();
        require(next != null);
        require(!gate.finish(initial)); // stale callback cannot free a newer slot
        require(gate.finish(next));     // valid completion can publish proof

        Long pending = gate.begin();
        require(pending != null);
        gate.invalidate();             // even malformed openApkInstaller revokes
        require(!gate.finish(pending));

        Long abandoned = gate.begin();
        require(abandoned != null);
        gate.finish(abandoned);        // malformed path or rejected submission
        Long last = gate.begin();
        require(last != null);
        gate.close();                  // cannot publish or accept work after destroy
        require(gate.begin() == null);
        require(!gate.finish(last));
        require(gate.begin() == null);
        System.out.println("VerificationAdmission PASS (10000 rejected busy requests)");
    }
}
