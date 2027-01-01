namespace StableConnect.Remote;

/// <summary>
/// 手指的操作按原来的快慢放出来。
///
/// 为什么要有：在外面网络会卡一下再好，这段时间的触摸消息堵住后挤在几毫秒里一起到。收到就马上执行的话，
/// 网页以为手指在几毫秒里滑过了那一大段，松手时按这个速度甩出去，一下子滚很远。
///
/// 怎么做：手机在每条触摸里带上手指当时的时间（ms）。两条之间隔多久，就至少隔多久再执行。
/// 网络正常时消息本来就是按这个间隔到的，到了就执行，不多等。
/// 攒下的落后慢慢追：滑动中间的快放，松手前那一段（决定甩多快）照原速。
/// 别的操作（按键、打字）不带时间，只保证还在原来的先后位置。
/// </summary>
sealed class TouchPacer
{
    /// <summary>差这么一点就不等了：平时的小抖动不会让滑动变慢</summary>
    const double Tolerance = 6;
    /// <summary>松手前这么久要照原速：浏览器按松手前约 100 毫秒算甩多快</summary>
    const double ReleaseWindow = 150;
    const double CatchUp = 0.9, FastForward = 0.25;
    /// <summary>抬起到再按下之间最多留这么久：比双击的 500 毫秒长，分开的两下不会并成双击</summary>
    const double MaxPause = 550;
    /// <summary>上一下是滑动（至少这么多条消息）就不怕并成双击，空档可以更短，好早点追上</summary>
    const int SwipeMessages = 7;
    const double SwipePause = 100;

    readonly record struct Item(string Json, double? Ms, bool Up, double Arrived);

    readonly List<Item> queue = [];
    double lastDue = double.MinValue, lastMs = double.NaN;
    bool lastUp, late;
    int strokes; // 这一下到现在几条

    public int Count => queue.Count;
    /// <summary>挤在一起到了几回、最久晚放了多少毫秒（写进运行记录）</summary>
    public int Bursts { get; private set; }
    public double MaxLate { get; private set; }

    /// <param name="ms">手指当时的时间（手机自己的时钟），没有 = null</param>
    /// <param name="up">有手指在这一条里抬起</param>
    public void Add(string json, double? ms, bool up, double now) => queue.Add(new Item(json, ms, up, now));

    public void Clear()
    {
        queue.Clear();
        lastDue = double.MinValue;
        lastMs = double.NaN;
        lastUp = false;
        strokes = 0;
    }

    /// <summary>最前面那条还要等几毫秒（0 = 现在就该执行）。队列不能是空的</summary>
    public double Wait(double now)
    {
        double left = Due() - now;
        return left < Tolerance ? 0 : left;
    }

    public string Take(double now)
    {
        var item = queue[0];
        lastDue = Due();
        queue.RemoveAt(0);
        if (item.Ms is { } ms)
        {
            lastMs = double.IsNaN(lastMs) ? ms : Math.Max(lastMs, ms);
            strokes = lastUp ? 1 : strokes + 1;
            lastUp = item.Up;
        }
        double waited = now - item.Arrived;
        MaxLate = Math.Max(MaxLate, waited);
        if (waited > 30 && !late) { late = true; Bursts++; }
        else if (waited < Tolerance) late = false;
        return item.Json;
    }

    double Due()
    {
        var item = queue[0];
        return Math.Max(item.Arrived, lastDue + Gap(item));
    }

    double Gap(Item item)
    {
        if (item.Ms is not { } ms || double.IsNaN(lastMs) || ms <= lastMs) return 0;
        double gap = ms - lastMs;
        if (lastUp) return Math.Min(gap, strokes >= SwipeMessages ? SwipePause : MaxPause);
        double newest = ms;
        foreach (var q in queue)
        {
            if (q.Ms is not { } at) continue;
            if (q.Up && at - ms <= ReleaseWindow) return gap * CatchUp;
            newest = Math.Max(newest, at);
        }
        return gap * (newest - ms > ReleaseWindow ? FastForward : CatchUp);
    }
}
