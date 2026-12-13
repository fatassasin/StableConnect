using System.Security.Cryptography;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 配置文件 data/config.json，第一次运行时自动生成。
/// 放在程序旁边而不是 AppData，方便你直接打开查看和修改。
/// </summary>
public sealed class AppConfig
{
    /// <summary>监听端口。手机访问 http://电脑的Tailscale地址:端口</summary>
    public int Port { get; set; } = 18765;

    /// <summary>访问令牌。每个 /api 请求都要在 X-Token 请求头里带上它</summary>
    public string Token { get; set; } = "";

    /// <summary>
    /// 手机 App 安装包的下载密钥（自动生成）。AltStore 下载安装包时带不了令牌，用它代替；
    /// 它只能下载安装包，不能遥控电脑
    /// </summary>
    public string DownloadKey { get; set; } = "";

    /// <summary>iOS 安装包在哪个 GitHub 仓库打包（"用户名/仓库名"）。留空 = 自动用项目文件夹对应的仓库</summary>
    public string UpdateRepo { get; set; } = "";

    /// <summary>手机传照片的文件夹（里面分"来自手机"、"发到手机"）。留空 = 图片\StableConnect</summary>
    public string PhotoFolder { get; set; } = "";

    /// <summary>允许从手机一键打开的程序。名字 → 命令。只有这里列出的才能打开</summary>
    public Dictionary<string, string> Apps { get; set; } = new()
    {
        ["记事本"] = "notepad.exe",
        ["计算器"] = "calc.exe",
    };

    static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        // 让中文原样写进文件，而不是变成反斜杠 u 开头的转义码
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static AppConfig LoadOrCreate(string path)
    {
        AppConfig config = File.Exists(path)
            ? JsonSerializer.Deserialize<AppConfig>(File.ReadAllText(path), JsonOptions) ?? new AppConfig()
            : new AppConfig();

        bool changed = false;
        if (string.IsNullOrWhiteSpace(config.Token)) { config.Token = NewToken(); changed = true; }
        if (string.IsNullOrWhiteSpace(config.DownloadKey))
        {
            config.DownloadKey = Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant();
            changed = true;
        }
        if (changed)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, JsonSerializer.Serialize(config, JsonOptions));
        }
        return config;
    }

    /// <summary>
    /// 生成 16 位随机令牌，格式 xxxx-xxxx-xxxx-xxxx。
    /// 去掉了 0/o、1/l/i 这类容易看错的字符，方便在手机上手动输入。
    /// </summary>
    static string NewToken()
    {
        const string alphabet = "abcdefghjkmnpqrstuvwxyz23456789";
        var chars = new char[16];
        for (int i = 0; i < chars.Length; i++)
            chars[i] = alphabet[RandomNumberGenerator.GetInt32(alphabet.Length)];
        var s = new string(chars);
        return $"{s[..4]}-{s[4..8]}-{s[8..12]}-{s[12..]}";
    }

    public bool DownloadKeyMatches(string? given) =>
        !string.IsNullOrEmpty(given) && CryptographicOperations.FixedTimeEquals(
            System.Text.Encoding.UTF8.GetBytes(given), System.Text.Encoding.UTF8.GetBytes(DownloadKey));

    /// <summary>忽略大小写、空格和横杠，用固定时间比较，防止通过响应快慢猜令牌</summary>
    public bool TokenMatches(string? given)
    {
        static byte[] Normalize(string s) => System.Text.Encoding.UTF8.GetBytes(
            new string(s.Where(char.IsLetterOrDigit).Select(char.ToLowerInvariant).ToArray()));

        if (string.IsNullOrEmpty(given)) return false;
        return CryptographicOperations.FixedTimeEquals(Normalize(given), Normalize(Token));
    }
}
