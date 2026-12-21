using Avalonia.Threading;

namespace ForgePTZ.RMIP;

/// <summary>Runs work on the UI thread; network callbacks use it to update observable state.</summary>
public static class Ui
{
    public static void Post(Action action)
    {
        if (Dispatcher.UIThread.CheckAccess()) action();
        else Dispatcher.UIThread.Post(action);
    }
}
