using System.Collections.Concurrent;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace StableConnect.Remote;

/// <summary>
/// 用 Windows 资源管理器同样的办法给照片、视频做预览图（视频取一帧）。
/// 装了 HEIF 扩展的话 iPhone 的 HEIC 也能出图。做好的图记在内存里，同一个文件不重复做。
/// </summary>
static class ShellThumbnail
{
    static readonly ConcurrentDictionary<string, byte[]> cache = new();
    static readonly SemaphoreSlim busy = new(2); // 同时最多做两张：视频取帧比较慢

    public static async Task<byte[]?> GetJpegAsync(FileInfo file, int size)
    {
        string key = $"{file.FullName}|{file.LastWriteTimeUtc.Ticks}|{file.Length}|{size}";
        if (cache.TryGetValue(key, out var hit)) return hit;
        await busy.WaitAsync();
        try
        {
            var jpeg = await RunStaAsync(() => Make(file.FullName, size));
            if (jpeg != null)
            {
                if (cache.Count > 300) cache.Clear();
                cache[key] = jpeg;
            }
            return jpeg;
        }
        finally
        {
            busy.Release();
        }
    }

    /// <summary>缩略图接口最好在 STA 线程里调（有些格式的解码器要求）</summary>
    static Task<T> RunStaAsync<T>(Func<T> work)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try { done.SetResult(work()); }
            catch (Exception e) { done.SetException(e); }
        }) { IsBackground = true, Name = "预览图" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        return done.Task;
    }

    static byte[]? Make(string path, int size)
    {
        IntPtr hbitmap = IntPtr.Zero;
        try
        {
            SHCreateItemFromParsingName(path, IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out var factory);
            try
            {
                // 只要真正的缩略图（不要文件图标）；可以比要的大，下面自己缩
                int hr = factory.GetImage(new NativeSize { Width = size, Height = size }, SIIGBF_BIGGERSIZEOK | SIIGBF_THUMBNAILONLY, out hbitmap);
                if (hr != 0 || hbitmap == IntPtr.Zero) return null;
            }
            finally
            {
                Marshal.ReleaseComObject(factory);
            }
            using var source = Image.FromHbitmap(hbitmap);
            double scale = Math.Min(1.0, (double)size / Math.Max(source.Width, source.Height));
            int w = Math.Max(1, (int)Math.Round(source.Width * scale)), h = Math.Max(1, (int)Math.Round(source.Height * scale));
            using var output = new Bitmap(w, h, PixelFormat.Format24bppRgb);
            using (var g = Graphics.FromImage(output))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.DrawImage(source, 0, 0, w, h);
            }
            var codec = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
            using var options = new EncoderParameters(1);
            options.Param[0] = new EncoderParameter(Encoder.Quality, 82L);
            using var ms = new MemoryStream();
            output.Save(ms, codec, options);
            return ms.ToArray();
        }
        catch (Exception)
        {
            return null; // 没有对应的解码器（比如没装 HEIF 扩展）之类：手机上显示图标
        }
        finally
        {
            if (hbitmap != IntPtr.Zero) DeleteObject(hbitmap);
        }
    }

    const int SIIGBF_BIGGERSIZEOK = 0x1;
    const int SIIGBF_THUMBNAILONLY = 0x8;

    [StructLayout(LayoutKind.Sequential)]
    struct NativeSize
    {
        public int Width;
        public int Height;
    }

    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItemImageFactory
    {
        [PreserveSig]
        int GetImage(NativeSize size, int flags, out IntPtr phbm);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(
        string path, IntPtr bindContext, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, out IShellItemImageFactory factory);

    [DllImport("gdi32.dll")]
    static extern bool DeleteObject(IntPtr hObject);
}
