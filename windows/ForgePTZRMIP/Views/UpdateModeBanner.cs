using System.Windows.Input;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace ForgePTZ.RMIP.Views;

/// <summary>Settings can only be uploaded while the controller is in Update Mode: an amber bar that says so.</summary>
public sealed class UpdateModeBanner : UserControl
{
    public static readonly StyledProperty<bool> CompactProperty =
        AvaloniaProperty.Register<UpdateModeBanner, bool>(nameof(Compact));
    public static readonly StyledProperty<ICommand?> CheckAgainProperty =
        AvaloniaProperty.Register<UpdateModeBanner, ICommand?>(nameof(CheckAgain));

    public bool Compact { get => GetValue(CompactProperty); set => SetValue(CompactProperty, value); }
    public ICommand? CheckAgain { get => GetValue(CheckAgainProperty); set => SetValue(CheckAgainProperty, value); }

    private readonly TextBlock _text = new() { TextWrapping = TextWrapping.Wrap, FontSize = 12, Foreground = new SolidColorBrush(Color.FromArgb(205, 0, 0, 0)) };
    private readonly Button _button;

    public UpdateModeBanner()
    {
        var title = new TextBlock { Text = "🔒  RM-IP500 NOT IN UPDATE MODE", Foreground = Brushes.Black, FontSize = 12 };
        title.Classes.Add("label");
        title.Foreground = Brushes.Black;
        _button = new Button
        {
            Content = "CHECK AGAIN",
            Background = Brushes.Black,
            Foreground = (IBrush?)Application.Current?.FindResource("Accent"),
            FontSize = 11,
            Padding = new Thickness(8, 2),
            CornerRadius = new CornerRadius(3),
            HorizontalAlignment = HorizontalAlignment.Left,
        };
        Content = new Border
        {
            Background = (IBrush?)Application.Current?.FindResource("Accent"),
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(9),
            Child = new StackPanel { Spacing = 6, Children = { title, _text, _button } },
        };
        Update();
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == CompactProperty || change.Property == CheckAgainProperty) Update();
    }

    private void Update()
    {
        _text.Text = Compact
            ? "To upload, set the panel to Update Mode: Maintenance › Update Mode › On. Then search again."
            : "To upload network settings or the camera table, set the panel to Update Mode first: on the RM-IP500, open Maintenance › Update Mode and turn it on. Then press Check Again. The panel leaves Update Mode after each network change.";
        _button.Command = CheckAgain;
        _button.IsVisible = CheckAgain != null;
    }
}
