using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;

namespace ForgePTZ.RMIP.Views;

public partial class SetupView : UserControl
{
    private bool _searched;

    public SetupView() => InitializeComponent();

    private SetupViewModel? Model => DataContext as SetupViewModel;

    protected override void OnAttachedToVisualTree(Avalonia.VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (_searched || Model == null) return;
        _searched = true;
        _ = Model.SearchAtStart();
    }

    private async void ExportCsv(object? sender, RoutedEventArgs e)
    {
        if (Model == null || TopLevel.GetTopLevel(this) is not { } top) return;
        var file = await top.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
        {
            Title = "Export CSV",
            SuggestedFileName = "RM-IP devices.csv",
            DefaultExtension = "csv",
            FileTypeChoices = [new FilePickerFileType("CSV") { Patterns = ["*.csv"] }],
        });
        if (file == null) return;
        await using var stream = await file.OpenWriteAsync();
        await using var writer = new StreamWriter(stream);
        await writer.WriteAsync(Model.Finder.Csv());
    }
}
