// Crate.exe - 黒い画面を出さずに Crate（app\server.ps1）を起動するだけの小さなランチャー
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Crate")]
[assembly: AssemblyProduct("Crate - Minecraft server builder")]
[assembly: AssemblyVersion("1.0.0.0")]

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, @"app\server.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("app\\server.ps1 が見つかりません。\nCrate.exe は Crate フォルダの中に置いたまま使ってください。", "Crate", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        string extra = args.Length > 0 ? " " + string.Join(" ", args) : "";
        var psi = new ProcessStartInfo(ps, "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"" + extra);
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        try { Process.Start(psi); }
        catch (Exception e) { MessageBox.Show("起動できませんでした: " + e.Message, "Crate", MessageBoxButtons.OK, MessageBoxIcon.Error); }
    }
}
