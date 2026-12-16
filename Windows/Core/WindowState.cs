using System.Drawing;

namespace TP85;

// UI-thread state. Modal dialogs and calls into WebView2 can dispatch more messages.
internal sealed class WindowState
{
    internal bool Failed { get; private set; }
    internal bool ConfirmingClose { get; private set; }
    internal bool SharePending { get; private set; }

    private Action? deferredError;

    // Return true only if the caller must initiate a new close.
    internal bool Fail(string message, TextWriter? stderr, Action<string> show)
    {
        if (Failed) return false;
        Failed = true;
        if (stderr != null) stderr.WriteLine(message);
        else if (ConfirmingClose) deferredError = () => show(message);
        else show(message);
        return !ConfirmingClose;
    }

    internal bool AllowClose(bool writing, Func<bool> confirm)
    {
        if (ConfirmingClose) return false;
        if (Failed || !writing) return true;
        ConfirmingClose = true;
        try
        {
            bool accepted = confirm();
            // The first dialog has returned. Keep the guard until the error is dismissed.
            var report = deferredError;
            deferredError = null;
            report?.Invoke();
            return accepted || Failed;
        }
        finally { ConfirmingClose = false; }
    }

    internal static (Rectangle Bounds, Size Minimum) Fit(Rectangle area, Size desired, Size minimum)
    {
        static Size Limit(Size value, Size maximum) =>
            new(Math.Min(value.Width, maximum.Width), Math.Min(value.Height, maximum.Height));
        var size = Limit(desired, area.Size);
        var origin = new Point(area.X + (area.Width - size.Width) / 2, area.Y + (area.Height - size.Height) / 2);
        return (new Rectangle(origin, size), Limit(minimum, size));
    }

    // Reading Source can pump a navigation or a process failure on this thread.
    internal static bool StillLocal(Func<bool> current, Func<bool> readSource) =>
        current() && readSource() && current();

    internal async Task<Reply?> ShareAsync(SemaphoreSlim queue, Func<bool> current, Func<Task<Reply>> run)
    {
        if (SharePending) throw new Issue("Partage du Wi-Fi en cours.", "busy");
        SharePending = true;
        try
        {
            await queue.WaitAsync();
            try { return current() ? await run() : null; }
            finally { queue.Release(); }
        }
        finally { SharePending = false; }
    }
}
