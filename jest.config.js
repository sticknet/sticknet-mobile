process.env.TZ = 'UTC';
const config = {
    verbose: true,
    testPathIgnorePatterns: ['node_modules'],
    transformIgnorePatterns: [
        // jest-expo default pattern plus the Firebase packages this project uses
        "node_modules/(?!((jest-)?react-native|@react-native(-community)?|@react-native-firebase)|expo(nent)?|@expo(nent)?/.*|@expo-google-fonts/.*|react-navigation|@react-navigation/.*|@sentry/react-native|native-base|react-native-svg)",
    ],
    preset: 'jest-expo',
    moduleNameMapper: {
        '.+\\.(css|styl|less|sass|scss)$': 'identity-obj-proxy',
        '.+\\.(jpg|jpeg|png|gif|eot|otf|webp|svg|ttf|woff|woff2|mp4|webm|wav|mp3|m4a|aac|oga)$':
            '<rootDir>/jest_setup/__mocks__/FileMock.js',
    },
    transform: {
        // '^.+\\.js$': '<rootDir>/node_modules/react-native/jest/preprocessor.js',
        '\\.[jt]sx?$': 'babel-jest',
    },
    setupFilesAfterEnv: [
        '@testing-library/jest-native/extend-expect',
        './jest_setup/jest.setup.js',
        './node_modules/react-native-gesture-handler/jestSetup.js',
        './jest_setup/__mocks__/StickProtocolModule.js',
    ],
    moduleFileExtensions: ['ts', 'tsx', 'js', 'jsx', 'json', 'node'],
    coverageDirectory: './coverage/',
    // collectCoverage: true,
};

module.exports = config;
