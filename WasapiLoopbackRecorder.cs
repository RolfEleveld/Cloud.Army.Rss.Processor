using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

public sealed class WasapiLoopbackRecorder : IDisposable
{
    private const int CLSCTX_ALL = 23;
    private const int AUDCLNT_SHAREMODE_SHARED = 0;
    private const int AUDCLNT_STREAMFLAGS_LOOPBACK = 0x00020000;
    private const int EDataFlow_eRender = 0;
    private const int ERole_eConsole = 0;
    private const long REFTIMES_PER_SEC = 10000000;
    private const short WAVE_FORMAT_PCM = 1;
    private const short WAVE_FORMAT_IEEE_FLOAT = 3;
    private const short WAVE_FORMAT_EXTENSIBLE = -2;
    private static readonly Guid SubtypePcm = new Guid("00000001-0000-0010-8000-00aa00389b71");
    private static readonly Guid SubtypeIeeeFloat = new Guid("00000003-0000-0010-8000-00aa00389b71");

    private readonly string _wavPath;
    private readonly ManualResetEventSlim _stopped = new ManualResetEventSlim(false);
    private Thread _thread;
    private volatile bool _running;
    private Exception _error;

    public WasapiLoopbackRecorder(string wavPath)
    {
        _wavPath = wavPath;
    }

    public void Start()
    {
        if (_thread != null)
        {
            throw new InvalidOperationException("Recorder is already running.");
        }

        _running = true;
        _thread = new Thread(CaptureLoop)
        {
            IsBackground = true,
            Name = "WasapiLoopbackRecorder"
        };
        _thread.SetApartmentState(ApartmentState.MTA);
        _thread.Start();
    }

    public void Stop()
    {
        _running = false;
        if (_thread != null)
        {
            _thread.Join(TimeSpan.FromSeconds(15));
            _thread = null;
        }

        if (_error != null)
        {
            throw new InvalidOperationException("WASAPI loopback capture failed.", _error);
        }
    }

    public void Dispose()
    {
        if (_running || _thread != null)
        {
            Stop();
        }
        _stopped.Dispose();
    }

    private void CaptureLoop()
    {
        IMMDeviceEnumerator enumerator = null;
        IMMDevice device = null;
        IAudioClient audioClient = null;
        IAudioCaptureClient captureClient = null;
        IntPtr formatPtr = IntPtr.Zero;
        FileStream wavStream = null;
        BinaryWriter writer = null;

        try
        {
            enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
            Marshal.ThrowExceptionForHR(enumerator.GetDefaultAudioEndpoint(EDataFlow_eRender, ERole_eConsole, out device));
            Guid audioClientId = typeof(IAudioClient).GUID;
            object audioClientObj;
            Marshal.ThrowExceptionForHR(device.Activate(ref audioClientId, CLSCTX_ALL, IntPtr.Zero, out audioClientObj));
            audioClient = (IAudioClient)audioClientObj;

            Marshal.ThrowExceptionForHR(audioClient.GetMixFormat(out formatPtr));
            WaveFormat format = WaveFormat.FromPointer(formatPtr);

            long bufferDuration = REFTIMES_PER_SEC;
            Marshal.ThrowExceptionForHR(audioClient.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_LOOPBACK,
                bufferDuration,
                0,
                formatPtr,
                IntPtr.Zero));

            Guid captureClientId = typeof(IAudioCaptureClient).GUID;
            object captureClientObj;
            Marshal.ThrowExceptionForHR(audioClient.GetService(ref captureClientId, out captureClientObj));
            captureClient = (IAudioCaptureClient)captureClientObj;

            wavStream = new FileStream(_wavPath, FileMode.Create, FileAccess.Write, FileShare.Read);
            writer = new BinaryWriter(wavStream);
            WritePcmWavHeader(writer, format, 0);

            Marshal.ThrowExceptionForHR(audioClient.Start());

            int bytesWritten = 0;
            while (_running)
            {
                Thread.Sleep(20);
                bytesWritten += DrainCapture(captureClient, writer, format);
            }

            bytesWritten += DrainCapture(captureClient, writer, format);
            Marshal.ThrowExceptionForHR(audioClient.Stop());

            writer.Flush();
            wavStream.Position = 0;
            WritePcmWavHeader(writer, format, bytesWritten);
            writer.Flush();
        }
        catch (Exception ex)
        {
            _error = ex;
        }
        finally
        {
            if (writer != null) writer.Dispose();
            if (wavStream != null) wavStream.Dispose();
            if (formatPtr != IntPtr.Zero) Marshal.FreeCoTaskMem(formatPtr);
            if (captureClient != null) Marshal.ReleaseComObject(captureClient);
            if (audioClient != null) Marshal.ReleaseComObject(audioClient);
            if (device != null) Marshal.ReleaseComObject(device);
            if (enumerator != null) Marshal.ReleaseComObject(enumerator);
            _stopped.Set();
        }
    }

    private static int DrainCapture(IAudioCaptureClient captureClient, BinaryWriter writer, WaveFormat format)
    {
        int bytesWritten = 0;
        uint packetLength;
        Marshal.ThrowExceptionForHR(captureClient.GetNextPacketSize(out packetLength));

        while (packetLength > 0)
        {
            IntPtr data;
            uint framesAvailable;
            int flags;
            ulong devicePosition;
            ulong qpcPosition;
            Marshal.ThrowExceptionForHR(captureClient.GetBuffer(out data, out framesAvailable, out flags, out devicePosition, out qpcPosition));

            int inputBytes = (int)framesAvailable * format.BlockAlign;
            byte[] input = new byte[inputBytes];
            bool silent = (flags & 0x2) == 0x2;
            if (!silent && data != IntPtr.Zero && inputBytes > 0)
            {
                Marshal.Copy(data, input, 0, inputBytes);
            }

            byte[] pcm = ConvertToPcm16(input, format);
            writer.Write(pcm);
            bytesWritten += pcm.Length;
            Marshal.ThrowExceptionForHR(captureClient.ReleaseBuffer(framesAvailable));
            Marshal.ThrowExceptionForHR(captureClient.GetNextPacketSize(out packetLength));
        }

        return bytesWritten;
    }

    private static byte[] ConvertToPcm16(byte[] input, WaveFormat format)
    {
        int bytesPerSample = format.BytesPerSample > 0 ? format.BytesPerSample : 1;
        int sampleCount = input.Length / bytesPerSample;
        byte[] output = new byte[sampleCount * 2];
        int outIndex = 0;

        for (int offset = 0; offset + format.BytesPerSample <= input.Length; offset += format.BytesPerSample)
        {
            short pcm;
            if (format.IsIeeeFloat && format.BitsPerSample == 32)
            {
                float sample = BitConverter.ToSingle(input, offset);
                pcm = FloatToPcm16(sample);
            }
            else if (!format.IsIeeeFloat && format.BitsPerSample == 16)
            {
                pcm = BitConverter.ToInt16(input, offset);
            }
            else if (!format.IsIeeeFloat && format.BitsPerSample == 24)
            {
                int sample = input[offset] | (input[offset + 1] << 8) | (input[offset + 2] << 16);
                if ((sample & 0x800000) != 0)
                {
                    sample |= unchecked((int)0xFF000000);
                }
                pcm = (short)(sample >> 8);
            }
            else if (!format.IsIeeeFloat && format.BitsPerSample == 32)
            {
                int sample = BitConverter.ToInt32(input, offset);
                pcm = (short)(sample >> 16);
            }
            else
            {
                throw new InvalidOperationException(
                    string.Format("Unsupported WASAPI mix format: tag={0} bits={1} float={2}", format.FormatTag, format.BitsPerSample, format.IsIeeeFloat));
            }

            output[outIndex++] = (byte)(pcm & 0xFF);
            output[outIndex++] = (byte)((pcm >> 8) & 0xFF);
        }

        return output;
    }

    private static short FloatToPcm16(float sample)
    {
        if (sample > 1f) sample = 1f;
        if (sample < -1f) sample = -1f;
        return (short)Math.Round(sample * 32767f);
    }

    private static void WritePcmWavHeader(BinaryWriter writer, WaveFormat format, int dataLength)
    {
        short channels = format.Channels;
        int sampleRate = format.SampleRate;
        short bitsPerSample = 16;
        short blockAlign = (short)(channels * (bitsPerSample / 8));
        int byteRate = sampleRate * blockAlign;

        writer.Write(new char[] { 'R', 'I', 'F', 'F' });
        writer.Write(36 + dataLength);
        writer.Write(new char[] { 'W', 'A', 'V', 'E' });
        writer.Write(new char[] { 'f', 'm', 't', ' ' });
        writer.Write(16);
        writer.Write(WAVE_FORMAT_PCM);
        writer.Write(channels);
        writer.Write(sampleRate);
        writer.Write(byteRate);
        writer.Write(blockAlign);
        writer.Write(bitsPerSample);
        writer.Write(new char[] { 'd', 'a', 't', 'a' });
        writer.Write(dataLength);
    }

    private sealed class WaveFormat
    {
        public short FormatTag;
        public short Channels;
        public int SampleRate;
        public short BlockAlign;
        public short BitsPerSample;
        public short BytesPerSample;
        public bool IsIeeeFloat;

        public static WaveFormat FromPointer(IntPtr ptr)
        {
            short formatTag = Marshal.ReadInt16(ptr, 0);
            short channels = Marshal.ReadInt16(ptr, 2);
            int sampleRate = Marshal.ReadInt32(ptr, 4);
            short blockAlign = Marshal.ReadInt16(ptr, 12);
            short bitsPerSample = Marshal.ReadInt16(ptr, 14);
            short cbSize = Marshal.ReadInt16(ptr, 16);
            bool isIeeeFloat = formatTag == WAVE_FORMAT_IEEE_FLOAT;

            if (formatTag == WAVE_FORMAT_EXTENSIBLE && cbSize >= 22)
            {
                byte[] guidBytes = new byte[16];
                Marshal.Copy(IntPtr.Add(ptr, 24), guidBytes, 0, 16);
                Guid subFormat = new Guid(guidBytes);
                if (subFormat == SubtypeIeeeFloat)
                {
                    isIeeeFloat = true;
                }
                else if (subFormat != SubtypePcm)
                {
                    throw new InvalidOperationException("Unsupported WASAPI mix subformat: " + subFormat);
                }
            }
            else if (formatTag != WAVE_FORMAT_PCM && formatTag != WAVE_FORMAT_IEEE_FLOAT)
            {
                throw new InvalidOperationException("Unsupported WASAPI mix format tag: " + formatTag);
            }

            if (channels <= 0 || bitsPerSample <= 0 || (bitsPerSample % 8) != 0)
            {
                throw new InvalidOperationException("Invalid WASAPI mix format.");
            }

            return new WaveFormat
            {
                FormatTag = formatTag,
                Channels = channels,
                SampleRate = sampleRate,
                BlockAlign = blockAlign,
                BitsPerSample = bitsPerSample,
                BytesPerSample = (short)(bitsPerSample / 8),
                IsIeeeFloat = isIeeeFloat
            };
        }
    }

    [ComImport]
    [Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject
    {
    }

    [ComImport]
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        int NotImpl1();
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [ComImport]
    [Guid("D666063F-1587-4E43-81F1-B948E807363F")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [ComImport]
    [Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioClient
    {
        [PreserveSig] int Initialize(int shareMode, int streamFlags, long hnsBufferDuration, long hnsPeriodicity, IntPtr pFormat, IntPtr audioSessionGuid);
        [PreserveSig] int GetBufferSize(out uint bufferSize);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint padding);
        [PreserveSig] int IsFormatSupported(int shareMode, IntPtr pFormat, out IntPtr closestMatch);
        [PreserveSig] int GetMixFormat(out IntPtr deviceFormat);
        [PreserveSig] int GetDevicePeriod(out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr eventHandle);
        [PreserveSig] int GetService(ref Guid interfaceId, [MarshalAs(UnmanagedType.IUnknown)] out object interfacePointer);
    }

    [ComImport]
    [Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioCaptureClient
    {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint numFramesToRead, out int flags, out ulong devicePosition, out ulong qpcPosition);
        [PreserveSig] int ReleaseBuffer(uint numFramesRead);
        [PreserveSig] int GetNextPacketSize(out uint numFramesInNextPacket);
    }
}
