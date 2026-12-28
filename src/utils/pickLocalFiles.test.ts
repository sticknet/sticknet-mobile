import {Alert, Platform} from 'react-native';
import {keepLocalCopy, pick} from '@react-native-documents/picker';
import {pickLocalFiles} from './pickLocalFiles';

jest.mock('@react-native-documents/picker', () => ({
    pick: jest.fn(),
    keepLocalCopy: jest.fn(),
    errorCodes: {OPERATION_CANCELED: 'OPERATION_CANCELED'},
    isErrorWithCode: (error: any) => typeof error?.code === 'string',
}));

const mockPick = pick as jest.Mock;
const mockKeepLocalCopy = keepLocalCopy as jest.Mock;
const picked = [
    {uri: 'content://docs/1', name: 'a.pdf', type: 'application/pdf', size: 1},
    {uri: 'content://docs/2', name: 'b.pdf', type: 'application/pdf', size: 2},
];

beforeEach(() => {
    jest.clearAllMocks();
    jest.spyOn(Alert, 'alert').mockImplementation(() => {});
});

test('on Android every file is copied before it is returned, and the copy replaces the picker URI', async () => {
    Platform.OS = 'android';
    mockPick.mockResolvedValue(picked);
    mockKeepLocalCopy.mockImplementation(async ({files: [file]}: any) => [
        {status: 'success', sourceUri: file.uri, localUri: `file:///data/${file.fileName}`},
    ]);
    const files = await pickLocalFiles();
    expect(files.map((f) => f.uri)).toEqual(['file:///data/a.pdf', 'file:///data/b.pdf']);
    expect(files[0]).toMatchObject({name: 'a.pdf', type: 'application/pdf'});
    expect(mockKeepLocalCopy).toHaveBeenCalledTimes(2);
    expect(mockKeepLocalCopy.mock.calls[0][0]).toEqual({
        files: [{uri: 'content://docs/1', fileName: 'a.pdf'}],
        destination: 'documentDirectory',
    });
    expect(Alert.alert).not.toHaveBeenCalled();
});

test('a file that could not be copied is left out and reported', async () => {
    Platform.OS = 'android';
    mockPick.mockResolvedValue(picked);
    mockKeepLocalCopy
        .mockResolvedValueOnce([{status: 'error', sourceUri: 'content://docs/1', copyError: 'gone'}])
        .mockResolvedValueOnce([{status: 'success', sourceUri: 'content://docs/2', localUri: 'file:///data/b.pdf'}]);
    const files = await pickLocalFiles();
    expect(files.map((f) => f.uri)).toEqual(['file:///data/b.pdf']);
    expect(Alert.alert).toHaveBeenCalledWith('Some files could not be read', expect.stringContaining('a.pdf'));
});

test('iOS files are returned as picked, and a cancelled pick is an empty list', async () => {
    Platform.OS = 'ios';
    mockPick.mockResolvedValue(picked);
    expect(await pickLocalFiles()).toEqual(picked);
    expect(mockKeepLocalCopy).not.toHaveBeenCalled();
    mockPick.mockRejectedValue({code: 'OPERATION_CANCELED'});
    expect(await pickLocalFiles()).toEqual([]);
    mockPick.mockRejectedValue(new Error('broken'));
    await expect(pickLocalFiles()).rejects.toThrow('broken');
});
