using Avalonia.Controls;
using Avalonia.Interactivity;

namespace ForgePTZ.RMIP.Views;

public partial class DeviceEditorView : UserControl
{
    public DeviceEditorView() => InitializeComponent();

    private DeviceEditorViewModel? Model => DataContext as DeviceEditorViewModel;
    private Window? Owner => TopLevel.GetTopLevel(this) as Window;

    private async void Upload(object? sender, RoutedEventArgs e)
    {
        if (Model is not { } model || Owner is not { } owner) return;
        var ok = await Dialogs.Confirm(owner, $"Upload these settings to {model.Device.Title}?",
            model.Summary + "\n\nThe device may restart. If the new IP address is on another subnet, this PC can lose contact with it.",
            "Upload to device");
        if (!ok) return;
        var (title, message) = await model.Upload();
        await Dialogs.Info(owner, title, message);
    }

    private async void OpenCameraTable(object? sender, RoutedEventArgs e)
    {
        if (Model is not { } model || Owner is not { } owner) return;
        var window = new CameraTableWindow(model.Finder, model.Device);
        await window.ShowDialog(owner);
    }
}
