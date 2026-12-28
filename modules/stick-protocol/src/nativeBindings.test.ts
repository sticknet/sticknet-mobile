import fs from 'fs';
import path from 'path';

// The wrapper binds native methods while the app's JavaScript loads. A method one platform does not export is then
// `undefined.bind(...)`, which throws before the first screen and leaves the app on its splash screen. Neither the
// native builds nor the type check can see that, so the two sides are compared here.
const read = (file: string) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const names = (source: string, pattern: RegExp) => new Set(Array.from(source.matchAll(pattern), (match) => match[1]));

const wrapper = read('src/StickProtocolModule.ts');
const used = new Set([
    ...names(wrapper, /nativeModule\.(\w+)\.bind/g),
    ...names(wrapper, /nativeModule\.(\w+)\(/g),
]);

test.each([
    ['iOS', 'ios/StickProtocolModule.swift'],
    ['Android', 'android/src/main/java/expo/modules/stickprotocol/StickProtocolModule.kt'],
])('%s exports every native method the wrapper uses', (_platform, file) => {
    const exported = names(read(file), /^\s*(?:Async)?Function\("(\w+)"\)/gm);
    expect(used.size).toBeGreaterThan(40);
    expect([...used].filter((name) => !exported.has(name))).toEqual([]);
});
