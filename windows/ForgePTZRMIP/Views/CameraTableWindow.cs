using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using CommunityToolkit.Mvvm.Input;
using ForgePTZ.RMIP.Bridge;
using ForgePTZ.RMIP.Setup;

namespace ForgePTZ.RMIP.Views;

/// <summary>Which camera sits on which button of an RM-IP controller, per group. Port of the macOS CameraTableView.</summary>
public sealed class CameraTableWindow : Window
{
    private readonly DeviceFinder _finder;
    private readonly Device _panel;
    private readonly CameraTableModel _table;
    private int _group = 1;

    private readonly StackPanel _rows = new() { Spacing = 4 };
    private readonly ChoicePicker _groups = new() { CellHeight = 24 };
    private readonly UpdateModeBanner _banner = new();
    private readonly TextBlock _error = new();
    private readonly TextBlock _busy = new() { Text = "READING…" };
    private readonly Button _refresh = Tile("REFRESH"), _revert = Tile("REVERT"), _close = Tile("CLOSE"), _upload = Tile("UPLOAD…", true);

    private static IBrush R(string key) => (IBrush?)Application.Current?.FindResource(key) ?? Brushes.Gray;

    private static Button Tile(string text, bool primary = false)
    {
        var b = new Button { Content = text, HorizontalAlignment = HorizontalAlignment.Stretch };
        b.Classes.Add("tile");
        if (primary) b.Classes.Add("primary");
        return b;
    }

    private static TextBlock Label(string text, double size = 11)
    {
        var t = new TextBlock { Text = text, FontSize = size };
        t.Classes.Add("label");
        return t;
    }

    public CameraTableWindow(DeviceFinder finder, Device panel)
    {
        _finder = finder;
        _panel = panel;
        _table = new CameraTableModel(panel.ReplyFrom, panel.Mac);
        Title = $"Camera table — {panel.Title}";
        Width = 640;
        SizeToContent = SizeToContent.Height;
        CanResize = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = R("Background");

        _error.Classes.Add("caption");
        _error.Classes.Add("error");
        _busy.Classes.Add("label");
        _banner.CheckAgain = new AsyncRelayCommand(() => _finder.Search());
        _groups.PropertyChanged += (_, e) =>
        {
            if (e.Property == ChoicePicker.SelectedValueProperty && int.TryParse(_groups.SelectedValue, out var g) && g != _group)
            {
                _group = g;
                Rebuild();
            }
        };

        var titleBar = new Border
        {
            Child = new Grid
            {
                ColumnDefinitions = new ColumnDefinitions("*,Auto"),
                Children = { SectionTitle($"CAMERA TABLE — {panel.Title.ToUpperInvariant()}"), WithColumn(Label($"{panel.Ip} · {panel.Model}".ToUpperInvariant(), 10), 1) },
            },
        };
        titleBar.Classes.Add("sectionbar");
        var body = new Border
        {
            Child = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    _banner,
                    new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), Children = { Label("GROUP"), WithColumn(WithMargin(_groups, new Thickness(8, 0, 0, 0)), 1) } },
                    _rows,
                    _error,
                    _busy,
                },
            },
        };
        body.Classes.Add("sectionbody");
        var footer = new Grid
        {
            ColumnDefinitions = new ColumnDefinitions("100,6,100,*,100,6,130"),
            Margin = new Thickness(12),
            Children = { _refresh, WithColumn(_revert, 2), WithColumn(_close, 4), WithColumn(_upload, 6) },
        };
        Content = new StackPanel
        {
            Children = { titleBar, body, new Border { Background = R("Panel"), BorderBrush = R("Border"), BorderThickness = new Thickness(0, 1, 0, 0), Child = footer } },
        };

        _refresh.Click += async (_, _) => await _table.Refresh();
        _revert.Click += (_, _) => _table.Revert();
        _close.Click += (_, _) => Close();
        _close.IsCancel = true;
        _upload.Click += async (_, _) => await Upload();
        _table.PropertyChanged += (_, _) => Rebuild();
        void FinderChanged(object? s, System.ComponentModel.PropertyChangedEventArgs e) => Rebuild();
        _finder.PropertyChanged += FinderChanged;
        Closed += (_, _) => _finder.PropertyChanged -= FinderChanged;
        Opened += async (_, _) => await _table.Refresh();
        Rebuild();
    }

    private static TextBlock SectionTitle(string text)
    {
        var t = new TextBlock { Text = text };
        t.Classes.Add("sectiontitle");
        return t;
    }

    private static T WithColumn<T>(T control, int column) where T : Control
    {
        Grid.SetColumn(control, column);
        return control;
    }

    private static T WithMargin<T>(T control, Thickness margin) where T : Control
    {
        control.Margin = margin;
        return control;
    }

    /// <summary>The panel as last found, so Update Mode turned on since opening counts.</summary>
    private bool Writable => _finder.Devices.FirstOrDefault(d => d.Mac == _panel.Mac)?.Writable ?? _panel.Writable;

    private IReadOnlyList<Device> Cameras => _finder.Cameras.ToList();

    private void Rebuild()
    {
        _banner.IsVisible = !Writable;
        _error.Text = _table.Error;
        _error.IsVisible = _table.Error != null;
        _busy.IsVisible = _table.Busy;
        _groups.Items = Enumerable.Range(1, CameraTable.Groups).Select(g =>
        {
            var count = _table.Assigned(g);
            return new Choice(g.ToString(), count > 0 ? $"{g} ({count})" : $"{g}");
        }).ToList();
        _groups.SelectedValue = _group.ToString();
        _groups.IsEnabled = _table.Loaded;
        _refresh.IsEnabled = !_table.Busy;
        _revert.IsEnabled = _table.HasEdits && !_table.Busy;
        _upload.IsEnabled = Writable && _table.HasEdits && !_table.Busy;

        _rows.Children.Clear();
        for (var button = 1; button <= CameraTable.ButtonsPerGroup; button++)
            _rows.Children.Add(Row(CameraTable.Slot(_group, button), button));
    }

    /// <summary>One button: a menu of the cameras found on the network, plus what the controller has on it now if that camera wasn't found.</summary>
    private Control Row(int number, int button)
    {
        var current = _table.Slot(number);
        var edited = _table.Edits.ContainsKey(number);
        var known = Cameras.FirstOrDefault(c => c.Mac.Equals(current.Mac, StringComparison.OrdinalIgnoreCase));
        var stale = !current.IsEmpty && (known == null || known.Ip != current.Ip);
        var choices = new List<CameraSlot> { CameraSlot.Empty };
        choices.AddRange(Cameras.Select(c => new CameraSlot(c.Mac, c.Ip, c.Name)));
        if (!current.IsEmpty && !choices.Contains(current)) choices.Add(current);
        string LabelFor(CameraSlot s)
        {
            if (s.IsEmpty) return "—";
            var asStored = s == current && (known == null || new CameraSlot(known.Mac, known.Ip, known.Name) != s);
            return $"{s.Name} ({s.Ip})" + (asStored ? " — as stored" : "");
        }
        var items = choices.Select(s => new Choice(s.Mac + "|" + s.Ip + "|" + s.Name, LabelFor(s))).ToList();
        var combo = new ComboBox
        {
            ItemsSource = items,
            SelectedIndex = choices.IndexOf(current),
            IsEnabled = _table.Loaded && !_table.Busy,
            Width = 360,
        };
        combo.Classes.Add("cell");
        combo.SelectionChanged += (_, _) =>
        {
            if (combo.SelectedIndex >= 0 && choices[combo.SelectedIndex] != current) _table.Set(number, choices[combo.SelectedIndex]);
        };
        var marks = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Width = 40 };
        if (edited) marks.Children.Add(new TextBlock { Text = "✎", Foreground = R("Accent"), [ToolTip.TipProperty] = "Changed, not uploaded yet" });
        if (stale)
            marks.Children.Add(new TextBlock
            {
                Text = "⚠",
                Foreground = R("Accent"),
                [ToolTip.TipProperty] = known == null ? "This camera wasn't found on the network."
                    : $"The controller has {current.Ip}, but the camera is at {known.Ip} now.",
            });
        return new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            Children = { WithWidth(Label($"BUTTON {button}"), 80), marks, combo },
        };
    }

    private static T WithWidth<T>(T control, double width) where T : Control
    {
        control.Width = width;
        return control;
    }

    private async Task Upload()
    {
        var ok = await Dialogs.Confirm(this, $"Upload these button assignments to {_panel.Title}?",
            string.Join("\n", _table.Summary), "Upload to controller");
        if (!ok) return;
        if (await _table.Apply())
            await Dialogs.Info(this, "Camera table updated", "The controller accepted the changes; the table was read back.");
    }
}
