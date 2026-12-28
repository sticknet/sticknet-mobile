/**
 * One progress bar from the first tap to the home screen, for login, registration and a password change.
 *
 * The flows run a handful of steps of very different kinds: a server round trip, a native key operation, Firebase,
 * the decryption of the account's data. Only the native key operations report progress (the library's KeysProgress
 * events, one per key). Every other step is given a share of the bar and an expected duration: the bar moves
 * towards the step's end over that time, so it is in motion while the step runs, and the next step takes over from
 * wherever it stands. A step that reports progress gets a range of the bar, `native`, which its events fill; until
 * the first event arrives the bar moves towards `value`, the start of the range, which covers the part of the
 * operation that has no events (a key derivation before the first key is written).
 *
 * Shares are set from measured durations on a mid-range phone, so the bar's speed is roughly even across steps; a
 * step that runs long holds the bar at its end, a step that finishes early hands the bar on, and nothing moves
 * backwards.
 */
export type TProgressStep = {
    /** What the user is told. */
    text: string;
    /** Where the bar heads during this step (0 to 1); with `native`, where it heads before the first event. */
    value: number;
    /** How long the move towards `value` takes; the expected duration of the step's unmeasured part. */
    durationMs: number;
    /** The range the step's KeysProgress events fill, when the step is a native key operation. */
    native?: [number, number];
};

export const IDLE_STEP: TProgressStep = {text: 'Processing...', value: 0, durationMs: 0};

export const LOGIN_STEPS = {
    /** The password hash and the login request. */
    signingIn: {text: 'Logging in...', value: 0.1, durationMs: 1500},
    /** reInitialize: one event per key restored. */
    restoringKeys: {text: 'Restoring your keys...', value: 0.1, durationMs: 300, native: [0.1, 0.65]},
    /** Profile, sender keys and groups, decrypted natively; Firebase and the connections list run alongside. */
    decrypting: {text: 'Decrypting your data...', value: 0.85, durationMs: 2000},
    /** Waiting for Firebase and the connections list when they are not done yet. */
    connecting: {text: 'Almost there...', value: 0.92, durationMs: 1000},
    /** The messages the login screen fetches before it shows the home screen. */
    messages: {text: 'Loading your messages...', value: 1, durationMs: 2500},
} satisfies Record<string, TProgressStep>;

export const REGISTER_STEPS = {
    /** initialize: the key derivation first (no events), then one event per PreKey. */
    creatingKeys: {text: 'Creating your keys...', value: 0.3, durationMs: 2500, native: [0.3, 0.5]},
    /** upload-pkb. */
    registeringKeys: {text: 'Securing your account...', value: 0.65, durationMs: 1500},
    /** The two sticky sessions and the Firebase sign-in, in parallel. */
    openingSessions: {text: 'Setting things up...', value: 0.9, durationMs: 2500},
    /** The self chat room and the last dispatches. */
    finishing: {text: 'Almost there...', value: 1, durationMs: 800},
} satisfies Record<string, TProgressStep>;

export const PASSWORD_CHANGE_STEPS = {
    /** reEncryptKeyBundle: one event per key re-sealed. */
    keys: {text: 'Securing your keys...', value: 0, durationMs: 200, native: [0, 0.6]},
    /** reEncryptCiphers, no events. */
    vault: {text: 'Securing your Vault...', value: 0.8, durationMs: 2000},
    /** The new hash and the change-password request. */
    saving: {text: 'Updating your password...', value: 1, durationMs: 1500},
} satisfies Record<string, TProgressStep>;

/**
 * The bar's position for `step`: inside the step's native range when its events have started (`fraction` is
 * progress / total of the last event, null before the first), otherwise the step's own value.
 */
export function progressValue(step: TProgressStep, fraction: number | null): number {
    if (!step.native || fraction === null) return clamp(step.value);
    const [from, to] = step.native;
    return clamp(from + (to - from) * clamp(fraction));
}

const clamp = (value: number) => Math.min(Math.max(value, 0), 1);
