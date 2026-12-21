using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace ForgePTZ.RMIP.Views;

/// <summary>Small modal dialogs in the ForgePTZ style: a confirmation and a message.</summary>
public static class Dialogs
{
    private static IBrush R(string key) => (IBrush?)Application.Current?.FindResource(key) ?? Brushes.Gray;

    public static Task<bool> Confirm(Window owner, string title, string message, string ok) =>
        Show(owner, title, message, ok, cancel: true);

    public static Task Info(Window owner, string title, string message) =>
        Show(owner, title, message, "OK", cancel: false);

    private static async Task<bool> Show(Window owner, string title, string message, string ok, bool cancel)
    {
        var result = false;
        var dialog = new Window
        {
            Title = title,
            Width = 460,
            SizeToContent = SizeToContent.Height,
            CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false,
            Background = R("Panel"),
        };
        var okButton = new Button { Content = ok.ToUpperInvariant(), MinWidth = 140, IsDefault = true };
        okButton.Classes.Add("tile");
        okButton.Classes.Add("primary");
        okButton.Click += (_, _) => { result = true; dialog.Close(); };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
        if (cancel)
        {
            var cancelButton = new Button { Content = "CANCEL", MinWidth = 100, IsCancel = true };
            cancelButton.Classes.Add("tile");
            cancelButton.Click += (_, _) => dialog.Close();
            buttons.Children.Add(cancelButton);
        }
        buttons.Children.Add(okButton);
        var heading = new TextBlock { Text = title.ToUpperInvariant(), FontSize = 13, Foreground = R("SectionTitle") };
        heading.Classes.Add("label");
        var body = new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap, Foreground = R("Value"), FontSize = 13 };
        dialog.Content = new StackPanel
        {
            Margin = new Thickness(18),
            Spacing = 14,
            Children = { heading, body, buttons },
        };
        await dialog.ShowDialog(owner);
        return result;
    }
}
