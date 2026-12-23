import type {StyleProp, ViewStyle} from 'react-native';

// react-native-progress forwards `style` to its root View but omits it from
// its prop typings. Declare it so <Progress.Bar style=…> type-checks.
declare module 'react-native-progress' {
    interface BarPropTypes {
        style?: StyleProp<ViewStyle>;
    }
    interface CirclePropTypes {
        style?: StyleProp<ViewStyle>;
    }
}
