import {Alert, Platform} from 'react-native';
import {
    errorCodes,
    isErrorWithCode,
    keepLocalCopy,
    pick,
    type DocumentPickerResponse,
} from '@react-native-documents/picker';

/**
 * Lets the user pick documents and returns them with a URI this app owns, or `[]` when the pick was cancelled.
 *
 * On Android the picker hands out `content://` URIs under a grant that does not outlive the pick, while the upload
 * and the viewers read the file later; a PDF opened from such a URI crashed the app with a permission denial. Every
 * picked file is therefore copied into the app's documents directory before anything else happens, and the copy's
 * URI is returned in the file's place. (The copies used to be made without being awaited, so the original URIs were
 * what the upload saw.) iOS imports the picked files into the app's container already. A file that could not be
 * copied is reported and left out.
 */
export async function pickLocalFiles(): Promise<DocumentPickerResponse[]> {
    let picked: DocumentPickerResponse[];
    try {
        picked = await pick({allowMultiSelection: true});
    } catch (error) {
        if (isErrorWithCode(error) && error.code === errorCodes.OPERATION_CANCELED) return [];
        throw error;
    }
    if (Platform.OS !== 'android') return picked;
    const files: DocumentPickerResponse[] = [];
    const failed: string[] = [];
    for (const item of picked) {
        const [copy] = await keepLocalCopy({
            files: [{uri: item.uri, fileName: item.name ?? 'item'}],
            destination: 'documentDirectory',
        });
        if (copy.status === 'success') files.push({...item, uri: copy.localUri});
        else failed.push(item.name ?? 'a file');
    }
    if (failed.length > 0) {
        Alert.alert(
            'Some files could not be read',
            `${failed.join(', ')} could not be copied from the picker. Try again, or pick from a different location.`,
        );
    }
    return files;
}
