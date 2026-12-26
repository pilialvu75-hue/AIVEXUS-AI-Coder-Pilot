package dev.aivexus.aivexus_ai_coder;

/**
 * Single UI-thread-owned admission slot. Hold it until the corresponding
 * worker result reaches the UI, not merely until its hash computation ends.
 * Rejected requests invalidate proof publication without freeing the slot.
 */
final class VerificationAdmission {
    private long epoch;
    private Long active;
    private boolean closed;

    Long begin() {
        invalidate();
        if (closed || active != null) return null;
        active = epoch;
        return active;
    }

    boolean finish(long request) {
        if (active == null || active.longValue() != request) return false;
        active = null;
        return !closed && epoch == request;
    }

    void invalidate() {
        ++epoch;
    }

    void close() {
        closed = true;
        invalidate();
    }
}
