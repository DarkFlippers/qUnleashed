// qUnleashed's one Windows download, `qunleashed_<version>_windows_x64.exe`:
// this launcher, then Marker, then a ZIP of the app's bundle with the Inno
// setup beside it as setup.exe. Built by .github/scripts/build/windows.ps1;
// docs/adr/0018-windows-installer-and-app-updates.md has the decisions.
//
// Two ways in, told apart by the arguments alone:
//
// - With the setup's switches - any argument that starts with `/`, such as
//   /VERYSILENT - it runs setup.exe with the same arguments and exits with its
//   exit code, showing nothing of its own. That is how the app updates itself
//   (lib/services/app_update/windows_installer.dart) and how winget installs
//   it. The app takes no argument of that shape.
// - With anything else, it unpacks the app into %TEMP% once per download and
//   runs it there.
//
// Compiled by the .NET Framework's csc.exe, which knows C# 5 and no later: no
// string interpolation, no `?.`, no expression-bodied members.

using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

internal static class Launcher
{
    private const string AppExe = "qunleashed.exe";
    private const string SetupExe = "setup.exe";
    private const string SentinelFile = ".qunleashed_payload_extracted";
    private const string PayloadFile = "payload.zip";

    // Folders in %TEMP%: kDownloadAppTempPrefix and kDownloadSetupTempPrefix
    // in lib/services/storage/paths.dart, so "delete settings and cache"
    // takes them.
    private const string AppTempPrefix = "qunleashed-self-";
    private const string SetupTempPrefix = "qunleashed-setup-";

    // In %TEMP%, when the app could not be started. kLaunchErrorTempName in
    // lib/services/storage/paths.dart, so "delete settings and cache" takes it.
    private const string LaunchErrorFile = "qunleashed-launch-error.txt";
    private static readonly byte[] Marker = Encoding.ASCII.GetBytes("\r\n__QUNLEASHED_PAYLOAD_BELOW__\r\n");

    // The launcher in front of the marker is about 150 KB, nearly all of it
    // the icon. A marker this far in is not ours, so the search stops here
    // rather than reading the whole download.
    private const int MarkerSearchBytes = 4 * 1024 * 1024;

    // What Inno Setup itself exits with when it cannot start, so a caller
    // that knows the setup's codes reads a launcher failure the same way.
    private const int SetupFailedToStart = 1;

    // qunleashed.iss has the same, for the setup's own boxes.
    private const string ReleasesUrl = "https://github.com/DarkFlippers/qUnleashed/releases";

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int MessageBox(IntPtr hWnd, string text, string caption, uint type);

    private const uint MbIconError = 0x00000010;

    [STAThread]
    private static int Main(string[] args)
    {
        string selfPath = Assembly.GetExecutingAssembly().Location;
        return IsSetupInvocation(args) ? RunSetup(selfPath, args) : RunApp(selfPath, args);
    }

    private static bool IsSetupInvocation(string[] args)
    {
        foreach (string arg in args)
        {
            if (arg.StartsWith("/", StringComparison.Ordinal))
            {
                return true;
            }
        }
        return false;
    }

    // Unpacks setup.exe alone into a folder of its own, runs it with [args],
    // waits, and removes the folder. The setup runs from there because it
    // cannot run from inside this file.
    private static int RunSetup(string selfPath, string[] args)
    {
        string workDir = Path.Combine(Path.GetTempPath(), SetupTempPrefix + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(workDir);
            string setupPath = Path.Combine(workDir, SetupExe);
            string payloadPath = Path.Combine(workDir, PayloadFile);
            WritePayload(selfPath, payloadPath);
            using (ZipArchive zip = ZipFile.OpenRead(payloadPath))
            {
                ZipArchiveEntry entry = zip.GetEntry(SetupExe);
                if (entry == null)
                {
                    throw new InvalidDataException("This download carries no " + SetupExe + ".");
                }
                entry.ExtractToFile(setupPath);
            }
            File.Delete(payloadPath);

            ProcessStartInfo startInfo = new ProcessStartInfo(setupPath)
            {
                UseShellExecute = false,
                Arguments = JoinArguments(args)
            };
            using (Process process = Process.Start(startInfo))
            {
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (Exception ex)
        {
            ReportSetupFailure(args, ex);
            return SetupFailedToStart;
        }
        finally
        {
            try
            {
                Directory.Delete(workDir, true);
            }
            catch (Exception)
            {
                // Best effort: a scanner may still hold a file this fresh, and
                // %TEMP% is the user's to clear.
            }
        }
    }

    // Silent by contract: winget and scripts wait on the exit code, and a box
    // would keep them waiting. So the reason goes where the setup's own would:
    // the /LOG= file, which the app reads back after an update that did not
    // take. The exception is the app's own update (/RELAUNCH=1): the app has
    // closed for it, nothing will start it again, and a box is the only way
    // left to tell the user - the setup's [Code] makes the same call.
    private static void ReportSetupFailure(string[] args, Exception ex)
    {
        string text = "The qUnleashed download could not start its setup: " + ex;
        Console.Error.WriteLine(text);
        bool relaunch = false;
        foreach (string arg in args)
        {
            if (arg.StartsWith("/LOG=", StringComparison.OrdinalIgnoreCase))
            {
                try
                {
                    File.AppendAllText(arg.Substring(5), DateTime.Now.ToString("s") + " " + text + Environment.NewLine);
                }
                catch (Exception)
                {
                    // Nowhere left to write it; stderr already has it.
                }
            }
            else if (string.Equals(arg, "/RELAUNCH=1", StringComparison.OrdinalIgnoreCase))
            {
                relaunch = true;
            }
        }
        if (relaunch)
        {
            MessageBox(IntPtr.Zero, text, "qUnleashed update failed", MbIconError);
        }
    }

    private static int RunApp(string selfPath, string[] args)
    {
        try
        {
            string hash = GetFileHashPrefix(selfPath);
            string workDir = Path.Combine(Path.GetTempPath(), AppTempPrefix + hash);
            string appPath = Path.Combine(workDir, AppExe);

            // One unpacking at a time per download. Unpacking shows nothing for
            // a few seconds, and a second double-click in that time would find
            // no sentinel and delete the folder from under the first.
            using (Mutex unpacking = new Mutex(false, "Local\\" + AppTempPrefix + hash))
            {
                try
                {
                    unpacking.WaitOne();
                }
                catch (AbandonedMutexException)
                {
                    // Owned now all the same. The one before was killed
                    // mid-way, and the sentinel says whether it finished.
                }
                try
                {
                    Unpack(selfPath, workDir, appPath);
                }
                finally
                {
                    unpacking.ReleaseMutex();
                }
            }

            ProcessStartInfo startInfo = new ProcessStartInfo(appPath)
            {
                UseShellExecute = false,
                WorkingDirectory = workDir,
                Arguments = JoinArguments(args)
            };

            using (Process process = Process.Start(startInfo))
            {
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (Exception ex)
        {
            // In full where it can be found again - a winexe has no console
            // to write it to - and the box says where.
            string saved = "";
            try
            {
                // In here too: a TEMP that cannot be read may be the very
                // failure being reported.
                string details = Path.Combine(Path.GetTempPath(), LaunchErrorFile);
                File.WriteAllText(details, ex.ToString());
                saved = "\n\nThe details are in " + details;
            }
            catch (Exception)
            {
                // The box still says what went wrong, if not in full.
            }
            MessageBox(
                IntPtr.Zero,
                "qUnleashed could not be started:\n\n" + ex.GetType().Name + ": " + ex.Message + saved +
                "\n\nIf it happens again, download it again from " + ReleasesUrl,
                "qUnleashed",
                MbIconError);
            return 1;
        }
    }

    // Unpacks the app into [workDir] unless a finished unpacking is there.
    private static void Unpack(string selfPath, string workDir, string appPath)
    {
        string sentinelPath = Path.Combine(workDir, SentinelFile);
        if (File.Exists(appPath) && File.Exists(sentinelPath))
        {
            return;
        }
        if (Directory.Exists(workDir))
        {
            Directory.Delete(workDir, true);
        }
        Directory.CreateDirectory(workDir);
        string payloadPath = Path.Combine(workDir, PayloadFile);
        WritePayload(selfPath, payloadPath);
        ZipFile.ExtractToDirectory(payloadPath, workDir);
        File.Delete(payloadPath);
        File.WriteAllText(sentinelPath, DateTime.UtcNow.ToString("O"));
    }

    // Copies the ZIP after the marker into [payloadPath], streaming: the
    // download is tens of megabytes, and the stub needs only its first few to
    // find the marker.
    private static void WritePayload(string selfPath, string payloadPath)
    {
        using (FileStream input = File.OpenRead(selfPath))
        {
            byte[] head = new byte[(int)Math.Min(input.Length, MarkerSearchBytes)];
            int read = 0;
            while (read < head.Length)
            {
                int n = input.Read(head, read, head.Length - read);
                if (n == 0)
                {
                    break;
                }
                read += n;
            }
            int markerIndex = IndexOf(head, read, Marker);
            if (markerIndex < 0)
            {
                throw new InvalidDataException("Embedded payload marker not found.");
            }
            input.Seek(markerIndex + Marker.Length, SeekOrigin.Begin);
            using (FileStream output = File.Create(payloadPath))
            {
                input.CopyTo(output);
            }
        }
    }

    private static string JoinArguments(string[] args)
    {
        StringBuilder builder = new StringBuilder();
        for (int i = 0; i < args.Length; i++)
        {
            if (i > 0)
            {
                builder.Append(' ');
            }
            builder.Append(QuoteArgument(args[i]));
        }
        return builder.ToString();
    }

    private static string QuoteArgument(string arg)
    {
        if (arg.Length == 0)
        {
            return "\"\"";
        }

        bool needsQuotes = arg.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) >= 0;
        if (!needsQuotes)
        {
            return arg;
        }

        StringBuilder builder = new StringBuilder();
        builder.Append('"');
        int backslashes = 0;
        foreach (char c in arg)
        {
            if (c == '\\')
            {
                backslashes++;
                continue;
            }
            if (c == '"')
            {
                builder.Append('\\', backslashes * 2 + 1);
                builder.Append('"');
                backslashes = 0;
                continue;
            }
            builder.Append('\\', backslashes);
            builder.Append(c);
            backslashes = 0;
        }
        builder.Append('\\', backslashes * 2);
        builder.Append('"');
        return builder.ToString();
    }

    private static int IndexOf(byte[] source, int length, byte[] pattern)
    {
        for (int i = 0; i <= length - pattern.Length; i++)
        {
            bool matched = true;
            for (int j = 0; j < pattern.Length; j++)
            {
                if (source[i + j] != pattern[j])
                {
                    matched = false;
                    break;
                }
            }
            if (matched)
            {
                return i;
            }
        }
        return -1;
    }

    private static string GetFileHashPrefix(string path)
    {
        using (SHA256 sha256 = SHA256.Create())
        using (FileStream stream = File.OpenRead(path))
        {
            byte[] hash = sha256.ComputeHash(stream);
            StringBuilder builder = new StringBuilder(16);
            for (int i = 0; i < 8; i++)
            {
                builder.Append(hash[i].ToString("x2"));
            }
            return builder.ToString();
        }
    }
}
