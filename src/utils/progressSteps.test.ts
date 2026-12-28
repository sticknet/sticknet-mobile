import {LOGIN_STEPS, PASSWORD_CHANGE_STEPS, REGISTER_STEPS, progressValue, type TProgressStep} from './progressSteps';

test('a step without events sits at its own value whatever the events say', () => {
    expect(progressValue(LOGIN_STEPS.decrypting, null)).toBe(0.85);
    expect(progressValue(LOGIN_STEPS.decrypting, 0.5)).toBe(0.85);
});

test('a native step heads to the start of its range, then its events fill the range', () => {
    expect(progressValue(LOGIN_STEPS.restoringKeys, null)).toBe(0.1);
    expect(progressValue(LOGIN_STEPS.restoringKeys, 0)).toBeCloseTo(0.1);
    expect(progressValue(LOGIN_STEPS.restoringKeys, 0.5)).toBeCloseTo(0.375);
    expect(progressValue(LOGIN_STEPS.restoringKeys, 1)).toBeCloseTo(0.65);
    expect(progressValue(LOGIN_STEPS.restoringKeys, 1.4)).toBeCloseTo(0.65, 5);
});

test.each([
    ['login', Object.values(LOGIN_STEPS)],
    ['registration', Object.values(REGISTER_STEPS)],
    ['password change', Object.values(PASSWORD_CHANGE_STEPS)],
])('%s steps never move the bar backwards and end at 1', (_flow, steps: TProgressStep[]) => {
    let last = 0;
    for (const step of steps) {
        const start = progressValue(step, step.native ? 0 : null);
        const end = progressValue(step, step.native ? 1 : null);
        expect(start).toBeGreaterThanOrEqual(last - 1e-9);
        expect(end).toBeGreaterThanOrEqual(start);
        last = end;
    }
    expect(last).toBe(1);
});
