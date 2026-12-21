using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;

namespace ForgePTZ.RMIP;

public partial class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var model = new MainViewModel();
            desktop.MainWindow = new Views.MainWindow { DataContext = model };
            // The capture runs on a background thread of Npcap: close it with the app.
            desktop.ShutdownRequested += (_, _) => model.Bridge.StopAll();
        }
        base.OnFrameworkInitializationCompleted();
    }
}
