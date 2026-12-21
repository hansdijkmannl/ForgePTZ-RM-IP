using System.Collections;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Data;
using Avalonia.Layout;
using Avalonia.Media;
using ForgePTZ.RMIP.Bridge;

namespace ForgePTZ.RMIP.Views;

/// <summary>Row of option cells; the selected one gets the amber cursor, like a Sony menu.</summary>
public sealed class ChoicePicker : UserControl
{
    public static readonly StyledProperty<IEnumerable?> ItemsProperty =
        AvaloniaProperty.Register<ChoicePicker, IEnumerable?>(nameof(Items));
    public static readonly StyledProperty<string?> SelectedValueProperty =
        AvaloniaProperty.Register<ChoicePicker, string?>(nameof(SelectedValue), defaultBindingMode: BindingMode.TwoWay);
    public static readonly StyledProperty<double> CellHeightProperty =
        AvaloniaProperty.Register<ChoicePicker, double>(nameof(CellHeight), 22);

    public IEnumerable? Items { get => GetValue(ItemsProperty); set => SetValue(ItemsProperty, value); }
    public string? SelectedValue { get => GetValue(SelectedValueProperty); set => SetValue(SelectedValueProperty, value); }
    public double CellHeight { get => GetValue(CellHeightProperty); set => SetValue(CellHeightProperty, value); }

    private readonly UniformGrid _grid = new() { Rows = 1 };

    public ChoicePicker()
    {
        Content = _grid;
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == ItemsProperty || change.Property == SelectedValueProperty
            || change.Property == CellHeightProperty || change.Property == IsEnabledProperty)
            Rebuild();
    }

    private void Rebuild()
    {
        _grid.Children.Clear();
        foreach (var item in Items?.OfType<Choice>() ?? [])
        {
            var selected = item.Value == SelectedValue;
            var button = new Button
            {
                Content = item.Label,
                Height = CellHeight,
                Margin = new Thickness(0, 0, 2, 0),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(6, 0),
            };
            button.Classes.Add("tile");
            if (selected) button.Classes.Add("primary");
            var value = item.Value;
            button.Click += (_, _) => SelectedValue = value;
            _grid.Children.Add(button);
        }
    }
}

/// <summary>A status lamp with a caps label, drawn as a small tile.</summary>
public sealed class StatusLamp : UserControl
{
    public static readonly StyledProperty<string?> TitleProperty =
        AvaloniaProperty.Register<StatusLamp, string?>(nameof(Title));
    public static readonly StyledProperty<IBrush?> LampProperty =
        AvaloniaProperty.Register<StatusLamp, IBrush?>(nameof(Lamp));

    public string? Title { get => GetValue(TitleProperty); set => SetValue(TitleProperty, value); }
    public IBrush? Lamp { get => GetValue(LampProperty); set => SetValue(LampProperty, value); }

    private readonly Ellipse _dot = new() { Width = 7, Height = 7, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock _text = new();

    public StatusLamp()
    {
        _text.Classes.Add("label");
        _text.Foreground = Brushes.White;
        Content = new Border
        {
            Background = (IBrush?)Application.Current?.FindResource("Tile"),
            BorderBrush = (IBrush?)Application.Current?.FindResource("Border"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(8, 2),
            Height = 22,
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { _dot, _text } },
        };
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property == TitleProperty) _text.Text = Title?.ToUpperInvariant();
        if (change.Property == LampProperty) _dot.Fill = Lamp;
    }
}

/// <summary>Simple drawing of the cabling, with live link lights on the PC's port. Port of the macOS WiringDiagram.</summary>
public sealed class WiringDiagram : Control
{
    public static readonly StyledProperty<Tap> TapProperty = AvaloniaProperty.Register<WiringDiagram, Tap>(nameof(Tap));
    public static readonly StyledProperty<string?> PortProperty = AvaloniaProperty.Register<WiringDiagram, string?>(nameof(Port));
    public static readonly StyledProperty<bool> LinkProperty = AvaloniaProperty.Register<WiringDiagram, bool>(nameof(Link));
    public static readonly StyledProperty<bool> BridgeOnProperty = AvaloniaProperty.Register<WiringDiagram, bool>(nameof(BridgeOn));

    public Tap Tap { get => GetValue(TapProperty); set => SetValue(TapProperty, value); }
    public string? Port { get => GetValue(PortProperty); set => SetValue(PortProperty, value); }
    public bool Link { get => GetValue(LinkProperty); set => SetValue(LinkProperty, value); }
    public bool BridgeOn { get => GetValue(BridgeOnProperty); set => SetValue(BridgeOnProperty, value); }

    static WiringDiagram()
    {
        AffectsRender<WiringDiagram>(TapProperty, PortProperty, LinkProperty, BridgeOnProperty);
    }

    private static IBrush R(string key) => (IBrush?)Application.Current?.FindResource(key) ?? Brushes.Gray;

    private sealed record Box(string Title, string Detail, Rect Rect, bool Highlight = false);
    private sealed record Cable(Point From, Point To, string Label, bool? Link, double LabelDx = 0, double LabelDy = -9);

    public override void Render(DrawingContext context)
    {
        // Drawn on a 640 × 230 grid, scaled to the space there is.
        var scale = Math.Min(Bounds.Width / 640, Bounds.Height / 230);
        if (scale <= 0) return;
        var dx = (Bounds.Width - 640 * scale) / 2;
        using var _ = context.PushTransform(Matrix.CreateScale(scale, scale) * Matrix.CreateTranslation(dx, 0));
        var (boxes, cables) = Layout();
        foreach (var c in cables)
        {
            var brush = c.Link == false ? R("Dim") : c.Link == true ? R("Online") : R("Label");
            var pen = new Pen(brush, 2.5, c.Link == false ? new DashStyle(new double[] { 2, 1.6 }, 0) : null, PenLineCap.Round, PenLineJoin.Round);
            var geometry = new StreamGeometry();
            using (var g = geometry.Open())
            {
                g.BeginFigure(c.From, false);
                if (Math.Abs(c.From.Y - c.To.Y) < 0.1 || Math.Abs(c.From.X - c.To.X) < 0.1) g.LineTo(c.To);
                else { g.LineTo(new Point(c.To.X, c.From.Y)); g.LineTo(c.To); } // right-angled, like a cable along a desk
                g.EndFigure(false);
            }
            context.DrawGeometry(null, pen, geometry);
            context.DrawEllipse(brush, null, c.From, 3.5, 3.5);
            context.DrawEllipse(brush, null, c.To, 3.5, 3.5);
            if (c.Label.Length > 0)
            {
                var text = Text(c.Label, 8.5, c.Link == true ? R("Online") : R("Label"), FontWeight.SemiBold);
                context.DrawText(text, new Point((c.From.X + c.To.X) / 2 + c.LabelDx - text.Width / 2, c.From.Y + c.LabelDy - text.Height / 2));
            }
        }
        foreach (var b in boxes)
        {
            context.DrawRectangle(b.Highlight ? R("Accent") : R("Tile"), b.Highlight ? null : new Pen(R("Border"), 1), b.Rect, 4, 4);
            var title = Text(b.Title, 10.5, b.Highlight ? Brushes.Black : R("Value"), FontWeight.SemiBold);
            var detail = Text(b.Detail, 9, b.Highlight ? new SolidColorBrush(Color.FromArgb(180, 0, 0, 0)) : R("Label"), FontWeight.Normal);
            var total = title.Height + (b.Detail.Length > 0 ? detail.Height + 2 : 0);
            var y = b.Rect.Center.Y - total / 2;
            context.DrawText(title, new Point(b.Rect.Center.X - title.Width / 2, y));
            if (b.Detail.Length > 0) context.DrawText(detail, new Point(b.Rect.Center.X - detail.Width / 2, y + title.Height + 2));
        }
    }

    private static FormattedText Text(string s, double size, IBrush brush, FontWeight weight)
    {
        var text = new FormattedText(s, System.Globalization.CultureInfo.CurrentUICulture, FlowDirection.LeftToRight,
            new Typeface(new FontFamily("Bahnschrift, Segoe UI"), FontStyle.Normal, weight, FontStretch.Condensed), size, brush)
        {
            TextAlignment = TextAlignment.Center,
        };
        return text;
    }

    private (List<Box>, List<Cable>) Layout()
    {
        var panel = new Rect(6, 60, 100, 54);
        var switchBox = new Rect(442, 50, 86, 120);
        var cameras = new Rect(562, 20, 72, 82);
        var switcher = new Rect(562, 128, 72, 42);
        var port = string.IsNullOrEmpty(Port) ? "?" : Port;
        if (Tap == Tap.Bridge)
        {
            var pc = new Rect(200, 40, 120, 150);
            return (new List<Box>
            {
                new("RM-IP500", "camera panel", panel),
                new("THIS PC", $"ForgePTZ RM-IP\nbridge {(BridgeOn ? "on" : "off")}", pc, BridgeOn),
                new("SWITCH", "network", switchBox),
                new("CAMERAS", "VISCA over IP", cameras),
                new("SWITCHER", "ATEM · vMix · Ross", switcher),
            }, new List<Cable>
            {
                new(new(panel.Right, 87), new(pc.Left, 87), "adapter A", BridgeOn),
                new(new(pc.Right, 87), new(switchBox.Left, 87), "adapter B", BridgeOn),
                new(new(pc.Right, 150), new(switchBox.Left, 150), "PC's own LAN, as now", null, 0, 10),
                new(new(switchBox.Right, 70), new(cameras.Left, 70), "", null),
                new(new(switchBox.Right, 150), new(switcher.Left, 150), "", null),
            });
        }
        var mac = new Rect(200, 160, 120, 56);
        return (new List<Box>
        {
            new("RM-IP500", "camera panel", panel),
            new("SWITCH", "mirror: RM port\n→ PC port", switchBox),
            new("THIS PC", "ForgePTZ RM-IP", mac, Link),
            new("CAMERAS", "VISCA over IP", cameras),
            new("SWITCHER", "ATEM · vMix · Ross", switcher),
        }, new List<Cable>
        {
            new(new(panel.Right, 87), new(switchBox.Left, 87), "RM port (mirrored)", null),
            new(new(mac.Right, mac.Center.Y), new(switchBox.Center.X, switchBox.Bottom), $"PC port · {port}", Link, -40),
            new(new(switchBox.Right, 70), new(cameras.Left, 70), "", null),
            new(new(switchBox.Right, 150), new(switcher.Left, 150), "", null),
        });
    }
}
