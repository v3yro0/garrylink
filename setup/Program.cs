namespace GLink;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--launcher", var root])
        {
            try { Launcher.Run(GameInstallation.Inspect(root)); }
            catch (Exception ex) { Environment.ExitCode = 1; TraceLauncherFailure(ex); }
            return;
        }
        if (args is ["--hosting" or "--hosting-auto", var path])
        {
            var automatic = args[0] == "--hosting-auto";
            try
            {
                var game = GameInstallation.Inspect(path);
                if (!automatic && HostingWindow.ActivateExisting(game)) return;
                Application.Run(new HostingWindow(game, automatic));
            }
            catch (Exception ex)
            {
                Environment.ExitCode = 1;
                if (!automatic)
                    MessageBox.Show(ex.Message, "GLink Hosting Manager", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            return;
        }
        Application.Run(new SetupWindow());
    }

    private static void TraceLauncherFailure(Exception ex) => System.Diagnostics.Trace.TraceError("{0}", ex.Message);
}
