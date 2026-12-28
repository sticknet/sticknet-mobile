import React, {FC, useEffect, useState} from 'react';
import Modal from 'react-native-modal';
import {StyleSheet, Text, View} from 'react-native';
import * as Progress from 'react-native-progress';
import {connect, ConnectedProps} from 'react-redux';
import FontistoIcon from '@sticknet/react-native-vector-icons/Fontisto';
import {widthPercentageToDP as w} from 'react-native-responsive-screen';
import StickProtocol from '@/modules/stick-protocol';
import {progressValue, type TProgressStep} from '@/src/utils/progressSteps';
import type {IApplicationState} from '@/src/types';

/**
 * The progress bar of login, registration and a password change. The flow's actions set the current step
 * (`appTemp.progressStep`, see utils/progressSteps.ts); the bar moves towards the step's value over the step's
 * expected duration, and a step that is a native key operation is filled by the library's KeysProgress events
 * instead. Events of a step that has none (a key operation running in the background) do not move the bar.
 */
interface OwnProps {
    isVisible: boolean;
    /** Overrides the step's text; the screens that share this modal leave the text to the step. */
    text?: string;
}

type Props = OwnProps & ConnectedProps<typeof connector>;

const EVENT_ANIMATION_MS = 250;

const ProgressModal: FC<Props> = ({isVisible, text, step}) => {
    // The last event, remembered with the step it arrived in: a new step starts before any of its events, so an
    // event of the previous step says nothing about this one.
    const [lastEvent, setLastEvent] = useState<{step: TProgressStep; fraction: number} | null>(null);
    useEffect(() => {
        const subscription = StickProtocol.addListener('KeysProgress', (event: {progress: number; total: number}) => {
            if (event.total > 0) setLastEvent({step, fraction: event.progress / event.total});
        });
        return () => subscription.remove();
    }, [step]);
    const fraction = lastEvent && lastEvent.step === step ? lastEvent.fraction : null;
    const value = progressValue(step, fraction);
    const duration =
        step.native && fraction !== null ? EVENT_ANIMATION_MS : Math.max(step.durationMs, EVENT_ANIMATION_MS);
    return (
        <Modal isVisible={isVisible} useNativeDriver hideModalContentWhileAnimating>
            <View style={s.modal}>
                <Text style={s.text}>
                    <FontistoIcon name="locked" size={16} color="#000" /> {text ?? step.text}
                </Text>
                <Progress.Bar
                    height={4}
                    width={w('80%')}
                    color="#6060FF"
                    borderColor="#fff"
                    unfilledColor="lightgrey"
                    progress={value}
                    animated
                    animationType="timing"
                    animationConfig={{duration}}
                    style={{marginTop: 24}}
                />
            </View>
        </Modal>
    );
};

const s = StyleSheet.create({
    modal: {
        width: w('90%'),
        backgroundColor: 'white',
        borderRadius: 20,
        justifyContent: 'space-around',
        alignItems: 'center',
        padding: 20,
    },
    text: {
        fontWeight: 'bold',
        fontSize: 16,
    },
});

const mapStateToProps = (state: IApplicationState) => ({step: state.appTemp.progressStep});

const connector = connect(mapStateToProps);

export default connector(ProgressModal);
