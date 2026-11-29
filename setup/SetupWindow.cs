using System.Diagnostics;

namespace GLink;

internal sealed class SetupWindow : Form
{
    private readonly TextBox path = new() { Dock = DockStyle.Fill, BorderStyle = BorderStyle.FixedSingle };
    private readonly Label status = new() { Dock = DockStyle.Fill, Text = "Select a Garry's Mod game folder." };
    private readonly Label inspection = new() { Dock = DockStyle.Fill, Text = "Select Detect to scan Steam libraries." };
    private readonly ProgressBar progress = new() { Dock = DockStyle.Fill };
    private readonly GlassButton connect = new("Connect to Garry's Mod", 175, true);
    private readonly GlassButton repair = new("Repair", 70);
    private readonly GlassButton update = new("Update", 70);
    private readonly GlassButton uninstall = new("Uninstall", 76);
    private readonly GlassButton browse = new("Browse…", 95);
    private readonly GlassButton detect = new("Detect Steam installation", 176);
    private readonly GlassButton hosting = new("Open Hosting Manager", 160);
    private readonly GlassButton companion = new("Start Companion", 132);
    private readonly CheckBox startup = new() { Text="Start at Windows sign-in",AutoSize=true };
    private readonly GlassButton cancel = new("Cancel", 75) { DialogResult = DialogResult.Cancel };
    private readonly Bitmap logo;
    private bool busy;

    public SetupWindow()
    {
        Text = "Connect to Garry's Mod";
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font("Segoe UI", 9);
        ForeColor = GlassButton.Ink;
        BackColor = Color.FromArgb(227, 240, 249);
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(640, 452);
        MinimumSize = new Size(590, 430);
        AcceptButton = connect;
        CancelButton = cancel;

        using (var stream = typeof(SetupWindow).Assembly.GetManifestResourceStream("GLink.Icon")!)
            Icon = new Icon(stream);
        using (var stream = typeof(SetupWindow).Assembly.GetManifestResourceStream("Payload/materials/glink/logo.png")!)
        using (var bitmap = new Bitmap(stream))
            logo = new Bitmap(bitmap);

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(14), ColumnCount = 1, RowCount = 10 };
        foreach (var height in new[] { 78, 22, 32, 36, 30, 46, 19 })
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, height));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 19));
        Controls.Add(layout);

        var header = new Panel { Dock = DockStyle.Fill };
        header.Controls.Add(new PictureBox { Image = logo, SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(68, 68) });
        header.Controls.Add(new Label { Text = Text, Font = new Font("Segoe UI", 19), AutoSize = true, Location = new Point(76, 4) });
        header.Controls.Add(new Label { Text = "Install the GLink client addon.", AutoSize = true, Location = new Point(78, 42) });
        layout.Controls.Add(header, 0, 0);

        layout.Controls.Add(new Label { Text = "Garry's Mod installation directory", AutoSize = true }, 0, 1);
        var input = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, Margin = Padding.Empty };
        input.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        input.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 98));
        path.Margin = new Padding(3, 5, 8, 3);
        input.Controls.Add(path, 0, 0);
        input.Controls.Add(browse, 1, 0);
        layout.Controls.Add(input, 0, 2);
        var utilities = new FlowLayoutPanel { Dock = DockStyle.Fill };
        utilities.Controls.AddRange([detect, hosting, companion]);
        layout.Controls.Add(utilities, 0, 3);
        layout.Controls.Add(startup,0,4);
        inspection.BorderStyle = BorderStyle.FixedSingle;
        inspection.Padding = new Padding(6);
        inspection.BackColor = Color.FromArgb(239, 247, 251);
        layout.Controls.Add(inspection, 0, 5);
        layout.Controls.Add(progress, 0, 6);
        layout.Controls.Add(status, 0, 7);

        var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
        actions.Controls.AddRange([connect, repair, update, uninstall, cancel]);
        layout.Controls.Add(actions, 0, 8);
        layout.Controls.Add(new Label { Text = "GLink 0.1.7", AutoSize = true }, 0, 9);
        GlassChrome.Attach(this, logo, ToggleMaximized);

        browse.Click += (_, _) =>
        {
            using var dialog = new FolderBrowserDialog { Description = "Select the Garry's Mod game folder", ShowNewFolderButton = false };
            if (Directory.Exists(path.Text)) dialog.InitialDirectory = path.Text;
            if (dialog.ShowDialog(this) == DialogResult.OK) path.Text = dialog.SelectedPath;
        };
        detect.Click += (_, _) => Detect();
        hosting.Click += (_, _) => OpenHosting();
        companion.Click += (_, _) =>
        {
            try
            {
                Launcher.StartInstalled(GameInstallation.Inspect(path.Text),startup.Checked);
                status.Text = "Companion started. Use Right Shift in Garry's Mod.";
            }
            catch (Exception ex) { ShowError(ex); }
        };
        cancel.Click += (_, _) => Close();
        connect.Click += async (_, _) => await Apply(SetupAction.Install);
        repair.Click += async (_, _) => await Apply(SetupAction.Repair);
        update.Click += async (_, _) => await Apply(SetupAction.Update);
        uninstall.Click += async (_, _) => await Apply(SetupAction.Uninstall);
        path.TextChanged += (_, _) => Inspect();
        Shown += (_, _) => Detect();
        FormClosing += (_, e) => e.Cancel = busy;
    }

    private void Inspect()
    {
        inspection.Text = "Select the directory containing the Garry's Mod executable.";
        repair.Enabled = update.Enabled = uninstall.Enabled = false;
        hosting.Enabled = false;
        companion.Enabled = startup.Enabled = false;
        startup.Checked = false;
        connect.Enabled = !busy;
        if (string.IsNullOrWhiteSpace(path.Text)) return;
        try
        {
            var game = GameInstallation.Inspect(path.Text);
            inspection.Text = game.Description + "\nPress Right Shift in Garry's Mod to open GLink.";
            var installed = File.Exists(Path.Combine(game.Target, "glink-install.json"));
            startup.Checked = Launcher.StartsAtSignIn(game);
            repair.Enabled = update.Enabled = uninstall.Enabled = installed && !busy;
            connect.Enabled = !installed && !busy;
            hosting.Enabled = !busy;
            companion.Enabled = installed && !busy;
            startup.Enabled = !busy;
        }
        catch (Exception ex) { inspection.Text = ex.Message; }
    }

    private void OpenHosting()
    {
        try
        {
            var game = GameInstallation.Inspect(path.Text);
            if (!File.Exists(Path.Combine(AppContext.BaseDirectory, "GLink.Server.exe")))
                throw new FileNotFoundException("Keep GLink.Server.exe next to GLink.exe.");
            var start = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false };
            start.ArgumentList.Add("--hosting");
            start.ArgumentList.Add(game.Root);
            using var process = Process.Start(start);
            status.Text = "Hosting Manager is opening. Use Add Server in Garry's Mod.";
        }
        catch (Exception ex) { ShowError(ex); }
    }

    private void Detect()
    {
        try
        {
            var candidates = GameInstallation.Detect().ToArray();
            foreach (var candidate in candidates)
            {
                try { _ = GameInstallation.Inspect(candidate); }
                catch (Exception ex) when (ex is IOException or InvalidOperationException or BadImageFormatException or UnauthorizedAccessException) { continue; }
                path.Text = candidate;
                status.Text = "Steam installation detected.";
                return;
            }
            status.Text = "No compatible installation detected. Browse to select a game folder.";
        }
        catch (Exception ex) { status.Text = $"Steam detection failed. {ex.Message}"; }
    }

    private async Task Apply(SetupAction action)
    {
        GameInstallation game;
        try { game = GameInstallation.Inspect(path.Text); }
        catch (Exception ex) { ShowError(ex); return; }

        bool signIn=startup.Checked;
        var decision = GlassChrome.Show(this, logo, "Approve GLink installation changes",
            $"{action} GLink in this folder?\n\n{game.Target}\n\n{game.Description}\n" +
            (action == SetupAction.Uninstall ? "Remove the GLink launcher from Windows sign-in." :
                (signIn ? "Start the companion now and at Windows sign-in." :
                          "Start the companion now. Windows sign-in startup stays off.")), true);
        if (decision != DialogResult.OK) return;

        busy = true;
        foreach (var control in new Control[] { path, browse, detect, hosting, companion, startup, connect, repair, update, uninstall, cancel })
            control.Enabled = false;
        progress.Value = 0;
        var updateProgress = new Progress<(int Percent, string Status)>(value =>
        {
            progress.Value = value.Percent;
            status.Text = value.Status;
        });
        try
        {
            status.Text = await Task.Run(() =>
            {
                if (action != SetupAction.Uninstall) Launcher.ValidateRelease();
                var result = AddonInstaller.Run(game, action, updateProgress);
                if (action == SetupAction.Uninstall) Launcher.Uninstall(game);
                else Launcher.Install(game,signIn);
                return result;
            });
            progress.Value = 100;
        }
        catch (Exception ex) { ShowError(ex); }
        finally
        {
            busy = false;
            path.Enabled = browse.Enabled = detect.Enabled = cancel.Enabled = true;
            Inspect();
        }
    }

    private void ShowError(Exception ex)
    {
        progress.Value = 0;
        status.Text = ex.Message;
        GlassChrome.Show(this, logo, "GLink setup error", ex.Message, false);
    }

    private void ToggleMaximized()
    {
        MaximizedBounds = Screen.FromControl(this).WorkingArea;
        WindowState = WindowState == FormWindowState.Maximized ? FormWindowState.Normal : FormWindowState.Maximized;
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            logo.Dispose();
            Icon?.Dispose();
        }
        base.Dispose(disposing);
    }
}
