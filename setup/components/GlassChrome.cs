using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;

namespace GLink;

internal static class GlassChrome
{
    private const int WindowCornerPreference = 33;
    private const int NonClientLeftButtonDown = 0xA1;
    private const int CaptionHit = 2;

    public static void Attach(Form form, Image logo, Action? maximize)
    {
        form.FormBorderStyle = FormBorderStyle.None;
        form.Padding = new Padding(1);
        form.HandleCreated += (_, _) =>
        {
            if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000)) return;
            int squareCorners = 1;
            _ = DwmSetWindowAttribute(form.Handle, WindowCornerPreference, ref squareCorners, sizeof(int));
        };
        form.Paint += (_, e) =>
        {
            using var border = new Pen(GlassButton.Border);
            e.Graphics.DrawRectangle(border, 0, 0, form.ClientSize.Width - 1, form.ClientSize.Height - 1);
        };

        var bar = new Panel { Dock = DockStyle.Top, Height = 30 };
        bar.Paint += (_, e) =>
        {
            using var fill = new LinearGradientBrush(bar.ClientRectangle, Color.FromArgb(235, 247, 255),
                Color.FromArgb(173, 206, 230), 90);
            e.Graphics.FillRectangle(fill, bar.ClientRectangle);
            using var border = new Pen(GlassButton.Border);
            e.Graphics.DrawLine(border, 0, bar.Height - 1, bar.Width, bar.Height - 1);
        };
        var icon = new PictureBox
        {
            Image = logo, SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(20, 20),
            Location = new Point(5, 4), BackColor = Color.Transparent
        };
        var title = new Label
        {
            AutoSize = true, Text = form.Text, Location = new Point(30, 6), BackColor = Color.Transparent
        };
        bar.Controls.Add(icon);
        bar.Controls.Add(title);
        form.Controls.Add(bar);

        void MoveWindow(object? sender, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            ReleaseCapture();
            SendMessage(form.Handle, NonClientLeftButtonDown, CaptionHit, 0);
        }

        bar.MouseDown += MoveWindow;
        title.MouseDown += MoveWindow;
        icon.MouseDown += MoveWindow;

        AddButton("×", "Close", form.Close);
        if (maximize is not null)
        {
            AddButton("□", "Maximize or restore", maximize);
            AddButton("–", "Minimize", () => form.WindowState = FormWindowState.Minimized);
        }

        void AddButton(string text, string name, Action action)
        {
            var button = new GlassButton(text, 30) { AccessibleName = name, Dock = DockStyle.Right, TabStop = false };
            button.Click += (_, _) => action();
            bar.Controls.Add(button);
        }
    }

    public static DialogResult Show(Form owner, Image logo, string title, string text, bool confirmation)
    {
        using var dialog = new Form
        {
            Text = title, Font = owner.Font, ForeColor = owner.ForeColor, BackColor = owner.BackColor,
            ClientSize = new Size(515, 190), StartPosition = FormStartPosition.CenterParent, ShowInTaskbar = false
        };
        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 2 };
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 35));
        layout.Controls.Add(new Label { Dock = DockStyle.Fill, Text = text }, 0, 0);
        var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
        var cancel = new GlassButton("Cancel", 80) { DialogResult = DialogResult.Cancel };
        var ok = new GlassButton(confirmation ? "Approve" : "OK", 90, true) { DialogResult = DialogResult.OK };
        if (confirmation) buttons.Controls.Add(cancel);
        buttons.Controls.Add(ok);
        layout.Controls.Add(buttons, 0, 1);
        dialog.Controls.Add(layout);
        dialog.AcceptButton = confirmation ? cancel : ok;
        dialog.CancelButton = confirmation ? cancel : ok;
        Attach(dialog, logo, null);
        return dialog.ShowDialog(owner);
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint window, int attribute, ref int value, int size);

    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    private static extern nint SendMessage(nint window, int message, nint parameter, nint data);
}
