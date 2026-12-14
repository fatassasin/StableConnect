using System.Net;
using System.Net.Sockets;
using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 手机和电脑之间现在走的是哪条路（问 Tailscale）：
///   lan     局域网直连（手机连着家里 WiFi）
///   direct  直连（手机在外面，但两边打通了，通常是 IPv6）
///   relay   中转（打不通，绕道 Tailscale 的中转服务器，很慢）
///   unknown 查不到（没装 Tailscale 命令行、或者手机不是通过 Tailscale 来的）
/// Tailscale 刚开始传数据时常常先走中转，几秒后打通了才换成直连，所以看画面期间要隔几秒再问一次。
/// </summary>
public static class NetPath
{
    public sealed record Info(string Kind, string Text)
    {
        public bool IsRelay => Kind == "relay";
    }

    public static readonly Info Unknown = new("unknown", "线路未知");

    public static async Task<Info> LookupAsync(IPAddress? phone)
    {
        try
        {
            if (phone == null) return Unknown;
            if (phone.IsIPv4MappedToIPv6) phone = phone.MapToIPv4();
            if (IPAddress.IsLoopback(phone)) return new("lan", "本机");
            var exe = TailscaleHttps.FindTailscale();
            if (exe == null) return Unknown;
            var (code, output) = await AppUpdates.RunAsync(exe, ["status", "--json"], TimeSpan.FromSeconds(5));
            if (code != 0) return Unknown;
            return Parse(output, phone.ToString());
        }
        catch
        {
            return Unknown;
        }
    }

    /// <summary>从 tailscale status --json 里找到这台手机，看它现在的连接方式</summary>
    public static Info Parse(string json, string phoneIp)
    {
        using var doc = JsonDocument.Parse(json);
        if (!doc.RootElement.TryGetProperty("Peer", out var peers) || peers.ValueKind != JsonValueKind.Object) return Unknown;
        foreach (var peer in peers.EnumerateObject())
        {
            var p = peer.Value;
            if (!p.TryGetProperty("TailscaleIPs", out var ips) || ips.ValueKind != JsonValueKind.Array) continue;
            if (!ips.EnumerateArray().Any(ip => ip.GetString() == phoneIp)) continue;

            string cur = Str(p, "CurAddr"), relay = Str(p, "Relay"), peerRelay = Str(p, "PeerRelay");
            if (cur.Length > 0)
            {
                if (IPEndPoint.TryParse(cur, out var ep) && IsPrivate(ep.Address)) return new("lan", "局域网直连");
                bool v6 = ep?.Address.AddressFamily == AddressFamily.InterNetworkV6;
                return new("direct", v6 ? "直连（IPv6）" : "直连");
            }
            if (peerRelay.Length > 0) return new("relay", "中转（自建中转）");
            if (relay.Length > 0) return new("relay", $"中转（{RelayName(relay)}）");
            return Unknown;
        }
        return Unknown;
    }

    static string Str(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";

    static bool IsPrivate(IPAddress a)
    {
        if (a.IsIPv4MappedToIPv6) a = a.MapToIPv4();
        if (a.AddressFamily == AddressFamily.InterNetwork)
        {
            var b = a.GetAddressBytes();
            return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168);
        }
        return a.IsIPv6LinkLocal || a.IsIPv6UniqueLocal;
    }

    static string RelayName(string code) => code switch
    {
        "hkg" => "香港",
        "tok" => "东京",
        "sin" => "新加坡",
        "sfo" => "旧金山",
        "lax" => "洛杉矶",
        "sea" => "西雅图",
        "fra" => "法兰克福",
        "lhr" => "伦敦",
        _ => code,
    };
}
