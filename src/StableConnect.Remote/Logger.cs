namespace StableConnect.Remote;

/// <summary>
/// 运行记录：遥控器在后台运行、没有黑色窗口了，所以每一行都
///   1. 记在内存里（最近 1000 行，托盘菜单"查看运行记录"打开时显示）
///   2. 写到 data\logs\年-月-日.log（保留 14 天）
/// </summary>
static class Logger
{
    const int MaxLines = 1000;
    static readonly object gate = new();
    static readonly Queue<string> recent = new();
    static string? folder;

    /// <summary>新的一行（在写日志的那个线程上触发）</summary>
    public static event Action<string>? LineAdded;

    public static string? Folder => folder;

    public static void Init(string dataDir)
    {
        folder = Path.Combine(dataDir, "logs");
        try
        {
            Directory.CreateDirectory(folder);
            foreach (var f in new DirectoryInfo(folder).GetFiles("*.log"))
                if (f.LastWriteTime < DateTime.Now.AddDays(-14)) f.Delete();
        }
        catch
        {
            // 日志文件夹有问题也不影响遥控器本身
        }
    }

    public static void Log(string message) => Write($"[{DateTime.Now:HH:mm:ss}] {message}");

    /// <summary>不带时间的一行（启动时的说明文字）</summary>
    public static void Plain(string message) => Write(message);

    static void Write(string line)
    {
        lock (gate)
        {
            recent.Enqueue(line);
            while (recent.Count > MaxLines) recent.Dequeue();
            if (folder != null)
            {
                try { File.AppendAllText(Path.Combine(folder, $"{DateTime.Now:yyyy-MM-dd}.log"), line + Environment.NewLine); }
                catch { }
            }
        }
        Console.WriteLine(line);
        LineAdded?.Invoke(line);
    }

    public static string[] Recent()
    {
        lock (gate) return recent.ToArray();
    }
}
