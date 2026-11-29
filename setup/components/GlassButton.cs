using System.Drawing.Drawing2D;

namespace GLink;

internal sealed class GlassButton : Button
{
    public static readonly Color Ink = Color.FromArgb(32, 57, 76);
    public static readonly Color Border = Color.FromArgb(143, 170, 189);
    private bool hovered;
    private bool pressed;
    private readonly bool primary;

    public GlassButton(string text, int width, bool primary = false)
    {
        Text = text;
        Size = new Size(width, 29);
        this.primary = primary;
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        ForeColor = Ink;
    }

    protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hovered = true; Invalidate(); }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hovered = pressed = false; Invalidate(); }
    protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); pressed = true; Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); pressed = false; Invalidate(); }

    protected override void OnPaint(PaintEventArgs e)
    {
        var area = ClientRectangle;
        if (area.IsEmpty) return;
        var top = Color.FromArgb(250, 253, 255);
        var bottom = Color.FromArgb(185, 213, 233);
        if (!Enabled) bottom = Color.FromArgb(212, 219, 224);
        else if (hovered) bottom = Color.FromArgb(146, 202, 238);
        else if (primary) bottom = Color.FromArgb(163, 208, 154);
        if (pressed) (top, bottom) = (bottom, top);

        using var brush = new LinearGradientBrush(area, top, bottom, 90);
        e.Graphics.FillRectangle(brush, area);
        using var pen = new Pen(Border);
        e.Graphics.DrawRectangle(pen, 0, 0, area.Width - 1, area.Height - 1);
        var flags = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis;
        TextRenderer.DrawText(e.Graphics, Text, Font, area, Enabled ? Ink : SystemColors.GrayText, flags);
        if (Focused) ControlPaint.DrawFocusRectangle(e.Graphics, Rectangle.Inflate(area, -4, -4));
    }
}
