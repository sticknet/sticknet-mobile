import {isIphoneX} from 'react-native-iphone-x-helper';
import DeviceInfo from 'react-native-device-info';
import {getStatusBarHeight, isIPhoneWithDynamicIsland, isIPhoneWithMonobrow} from './StatusBar';

export const isIphoneXD =
    isIphoneX() || DeviceInfo.hasDynamicIsland() || isIPhoneWithMonobrow() || isIPhoneWithDynamicIsland();

export function hasNotch() {
    return DeviceInfo.hasNotch() || isIphoneXD;
}

export const statusBarHeight = getStatusBarHeight();
