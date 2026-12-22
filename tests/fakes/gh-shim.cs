// gh.exe for the Windows test legs. gh ships as a native executable, and a .cmd in its
// place would hand every argument to cmd.exe, which reads the | in a --jq expression as a
// pipe. This parses its arguments as gh does, and runs tests/fakes/gh with them.
//
//   FAKE_GH_BASH     Git Bash
//   FAKE_GH_SCRIPT   tests/fakes/gh
using System;
using System.Diagnostics;
using System.IO;
using System.Text;

static class FakeGh
{
    static int Main(string[] args)
    {
        string argvFile = Path.GetTempFileName();
        try
        {
            using (var w = new StreamWriter(argvFile, false, new UTF8Encoding(false)))
                foreach (string a in args) { w.Write(a); w.Write('\0'); }

            var start = new ProcessStartInfo(
                Environment.GetEnvironmentVariable("FAKE_GH_BASH"),
                "\"" + Environment.GetEnvironmentVariable("FAKE_GH_SCRIPT") + "\" --argv-file \"" +
                argvFile.Replace('\\', '/') + "\"");
            start.UseShellExecute = false;
            using (var p = Process.Start(start)) { p.WaitForExit(); return p.ExitCode; }
        }
        finally { File.Delete(argvFile); }
    }
}
