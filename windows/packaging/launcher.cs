// qUnleashed's one Windows download, `qunleashed_<version>_windows_x64.exe`:
// this launcher, then Marker, then a ZIP of the app's bundle with the Inno
// setup beside it as SetupExe. Built by .github/scripts/build/windows.ps1;
// docs/adr/0018-windows-installer-and-app-updates.md has the decisions.
//
// Three ways in, told apart by the arguments alone:
//
// - With the setup's switches - any argument that starts with `/`, such as
//   /VERYSILENT - it runs the setup with the same arguments and exits with its
//   exit code, showing nothing of its own. That is how winget installs it,
//   and how 0.19.0 dev builds from before the update window update
//   themselves. The app takes no argument of that shape.
// - With UpdateSwitch, the app's own update
//   (lib/services/app_update/windows_installer.dart), it unpacks the app into
//   a folder of its own and runs it, with the same arguments and %TEMP% as
//   its working folder: the app opens its window at "Updating qUnleashed..."
//   and runs the setup from beside itself. The folder is removed once the app
//   has exited.
// - With anything else, it unpacks the app into %TEMP% once per download and
//   runs it there. Later starts put back what went missing from that copy.
//
// Compiled by the .NET Framework's csc.exe, which knows C# 5 and no later: no
// string interpolation, no `?.`, no expression-bodied members.

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.ExceptionServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

internal static class Launcher
{
    private const string AppExe = "qunleashed.exe";
    // Not setup.exe: see $SetupName in .github/scripts/build/windows.ps1 (#863).
    private const string SetupExe = "qunleashed_setup.exe";

    // Written once the app is unpacked, with the files that make it up: the
    // size and the name of each on a line of its own, and how many they are on
    // the last - so a list cut short is known for one.
    private const string SentinelFile = ".qunleashed_payload_extracted";
    private const string PayloadFile = "payload.zip";

    // AppUpdateRequest.updateSwitch and readySwitch in
    // lib/services/windows_setup/switches.dart, which a test holds.
    private const string UpdateSwitch = "--update";
    private const string ReadySwitch = "--ready";

    // Folders in %TEMP%: kDownloadAppTempPrefix and kDownloadSetupTempPrefix
    // in lib/services/storage/paths.dart, so "delete settings and cache"
    // takes them.
    private const string AppTempPrefix = "qunleashed-self-";
    private const string SetupTempPrefix = "qunleashed-setup-";

    // In %TEMP%, when the app could not be started, or ended with an error
    // while a file of it was missing. kLaunchErrorTempName in
    // lib/services/storage/paths.dart, so "delete settings and cache" takes it.
    private const string LaunchErrorFile = "qunleashed-launch-error.txt";

    // ERROR_DISK_FULL, as an IOException has it.
    private const int DiskFull = unchecked((int)0x80070070);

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
        if (IsSetupInvocation(args))
        {
            return RunSetup(selfPath, args);
        }
        if (Array.IndexOf(args, UpdateSwitch) >= 0)
        {
            return RunUpdate(selfPath, args);
        }
        return RunApp(selfPath, args);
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

    // A folder of its own in %TEMP%, for what runs once and is then removed:
    // kDownloadSetupTempPrefix in lib/services/storage/paths.dart, so "delete
    // settings and cache" takes one left behind.
    private static string NewWorkDir()
    {
        return Path.Combine(Path.GetTempPath(), SetupTempPrefix + Guid.NewGuid().ToString("N"));
    }

    // Best effort, tried again for a few seconds: what ran from the folder can
    // hold a file in it for a moment after it exits - the crash handler the
    // app starts, a scanner reading a file this fresh. %TEMP% is the user's
    // to clear, and "delete settings and cache" takes what is left.
    private static void RemoveWorkDir(string workDir)
    {
        for (int tries = 0; ; tries++)
        {
            try
            {
                Directory.Delete(workDir, true);
                return;
            }
            catch (Exception)
            {
                if (tries >= 20 || !Directory.Exists(workDir))
                {
                    return;
                }
            }
            Thread.Sleep(250);
        }
    }

    // Unpacks the setup alone into a folder of its own, runs it with [args],
    // waits, and removes the folder. The setup runs from there because it
    // cannot run from inside this file.
    private static int RunSetup(string selfPath, string[] args)
    {
        string workDir = NewWorkDir();
        try
        {
            Directory.CreateDirectory(workDir);
            string setupPath = Path.Combine(workDir, SetupExe);
            using (FileStream payload = CreatePayload(workDir))
            {
                WritePayload(selfPath, payload);
                ZipArchiveEntry entry = new ZipArchive(payload).GetEntry(SetupExe);
                if (entry == null)
                {
                    throw new InvalidDataException("This download carries no " + SetupExe + ".");
                }
                entry.ExtractToFile(setupPath);
            }
            return RunAndWait(setupPath, Environment.CurrentDirectory, args);
        }
        catch (Exception ex)
        {
            ReportSetupFailure(args, ex);
            return SetupFailedToStart;
        }
        finally
        {
            RemoveWorkDir(workDir);
        }
    }

    // The app's own update: the whole app unpacked into a folder of its own,
    // run with [args], and the folder removed once it has exited. Not
    // RunApp's folder, which stays for the next double-click: this download
    // runs once, and the copy is a hundred megabytes nothing else would clear.
    // The app starts in %TEMP% rather than in the folder, so nothing it starts
    // - the setup, and the app the setup starts again - holds the folder.
    //
    // The app that asked waits for its window, and gives up after a minute.
    // When there will be none - the app here ended without taking the
    // update, or could not be unpacked or started - this says so at once,
    // through the file it waits on (TellUpdatingApp), and the app shows the
    // update as failed. When the app here could not be unpacked or started
    // and the updating app has already stopped waiting, a box says so
    // instead.
    private static int RunUpdate(string selfPath, string[] args)
    {
        string workDir = NewWorkDir();
        try
        {
            Directory.CreateDirectory(workDir);
            Exception failure;
            ExtractApp(selfPath, workDir, false, out failure);
            if (failure != null)
            {
                ExceptionDispatchInfo.Capture(failure).Throw();
            }
            int code = RunAndWait(Path.Combine(workDir, AppExe), Path.GetTempPath(), args);
            TellUpdatingApp(args, "The update window ended with code " + code + " without taking the update.");
            return code;
        }
        catch (Exception ex)
        {
            if (TellUpdatingApp(args, "The download could not start the update window: " + ex))
            {
                return 1;
            }
            return ReportAppFailure(ex);
        }
        finally
        {
            RemoveWorkDir(workDir);
        }
    }

    // Writes [why] into the file the updating app waits on (ReadySwitch),
    // which it reads as "no window is coming". Only into a file still there:
    // the window deletes it once it is up, and the app once it gives up, and
    // either way there is nobody left to tell. Whether it was written.
    private static bool TellUpdatingApp(string[] args, string why)
    {
        string prefix = ReadySwitch + "=";
        foreach (string arg in args)
        {
            if (!arg.StartsWith(prefix, StringComparison.Ordinal) || arg.Length == prefix.Length)
            {
                continue;
            }
            try
            {
                using (FileStream stream = new FileStream(arg.Substring(prefix.Length), FileMode.Truncate, FileAccess.Write))
                using (StreamWriter writer = new StreamWriter(stream, new UTF8Encoding(false)))
                {
                    writer.Write(why);
                }
                return true;
            }
            catch (Exception)
            {
                return false;
            }
        }
        return false;
    }

    // Silent by contract: winget and scripts wait on the exit code, and a box
    // would keep them waiting. So the reason goes where the setup's own would:
    // the /LOG= file, which the app reads back after an update that did not
    // take. The exception is the update of a 0.19.0 dev build from before the
    // update window (/RELAUNCH=1): the app has closed for it, nothing will
    // start it again, and a box is the only way left to tell the user - the
    // setup's [Code] makes the same call.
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

            // One unpacking at a time per download. It shows nothing for a few
            // seconds, and a second double-click in that time could not open
            // the ZIP, which the first holds.
            List<string> files;
            Exception failure;
            using (Mutex unpacking = new Mutex(false, "Local\\" + AppTempPrefix + hash))
            {
                try
                {
                    unpacking.WaitOne();
                }
                catch (AbandonedMutexException)
                {
                    // Owned now all the same. The one before was killed
                    // mid-way, and Unpack sees what is left to do.
                }
                try
                {
                    files = Unpack(selfPath, workDir, out failure);
                }
                finally
                {
                    unpacking.ReleaseMutex();
                }
            }

            try
            {
                // The app gets another working directory than this process has.
                string[] absolute = Array.ConvertAll(args, arg => File.Exists(arg) ? Path.GetFullPath(arg) : arg);
                int code = RunAndWait(Path.Combine(workDir, AppExe), workDir, absolute);
                if (code != 0)
                {
                    ThrowIfMissing(workDir, files, failure);
                }
                return code;
            }
            catch (Win32Exception ex)
            {
                // Windows did not start the app itself. Without another file of
                // it, Windows starts it and it ends with an error.
                ThrowIfMissing(workDir, files.FindAll(IsApp), failure ?? ex);
                throw;
            }
        }
        catch (Exception ex)
        {
            return ReportAppFailure(ex);
        }
    }

    // The app did not start, or ended with an error. When a file of it is
    // missing, names that instead: Windows' own box, if it showed one, says
    // neither where the file should be nor what to do.
    private static void ThrowIfMissing(string workDir, List<string> files, Exception failure)
    {
        string missing = files.Find(file => !IsWhole(workDir, file));
        if (missing == null)
        {
            return;
        }
        throw new FileNotFoundException(
            NameIn(missing) + " is missing or incomplete in " + workDir + "." +
            (failure == null ? "" : "\n\n" + failure.Message) +
            "\n\nAn antivirus on this computer may have removed it. If so, allow qUnleashed there, then start it again.",
            failure);
    }

    private static int RunAndWait(string appPath, string workingDirectory, string[] args)
    {
        ProcessStartInfo startInfo = new ProcessStartInfo(appPath)
        {
            UseShellExecute = false,
            WorkingDirectory = workingDirectory,
            Arguments = JoinArguments(args)
        };
        using (Process process = Process.Start(startInfo))
        {
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    // The app could not be unpacked or started, or ended with an error while a
    // file of it was missing. In full where it can be found again - a winexe
    // has no console to write it to - and the box says where.
    private static int ReportAppFailure(Exception ex)
    {
        string saved = "";
        try
        {
            // In here too: a TEMP that cannot be read may be the very failure
            // being reported.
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
            "qUnleashed could not be started, or ended with an error:\n\n" + ex.GetType().Name + ": " + ex.Message + saved +
            // Downloaded again, it would find the same folder.
            (ex is FileNotFoundException ? "" : "\n\nIf it happens again, download it again from " + ReleasesUrl),
            "qUnleashed",
            MbIconError);
        return 1;
    }

    // Unpacks the app into [workDir], or puts back what an antivirus or a
    // cleaner took from a copy unpacked there before, and answers the files
    // that make it up. Throws when there is no whole copy yet and none can be
    // made. A file that cannot be written does not stop the start, nor does a
    // repair that fails: most files are for one tool or one screen. [failure]
    // has why.
    private static List<string> Unpack(string selfPath, string workDir, out Exception failure)
    {
        failure = null;
        string sentinelPath = Path.Combine(workDir, SentinelFile);
        List<string> files = ReadSentinel(sentinelPath);
        if (files == null)
        {
            Directory.CreateDirectory(workDir);
            files = ExtractApp(selfPath, workDir, false, out failure);
            File.WriteAllText(sentinelPath, string.Join("\n", files) + "\n" + files.Count);
        }
        else if (!files.TrueForAll(file => IsWhole(workDir, file)))
        {
            try
            {
                ExtractApp(selfPath, workDir, true, out failure);
            }
            catch (Exception ex)
            {
                failure = ex;
            }
        }
        return files;
    }

    // The files [sentinelPath] lists, or null without a whole list.
    private static List<string> ReadSentinel(string sentinelPath)
    {
        if (!File.Exists(sentinelPath))
        {
            return null;
        }
        List<string> files = new List<string>(File.ReadAllLines(sentinelPath));
        int count = files.Count - 1;
        if (count < 1 || files[count] != count.ToString())
        {
            return null;
        }
        files.RemoveAt(count);
        return files;
    }

    // Whether [workDir] has [file], a line of the sentinel, at its size.
    private static bool IsWhole(string workDir, string file)
    {
        FileInfo found = new FileInfo(Path.Combine(workDir, NameIn(file)));
        return found.Exists && file.StartsWith(found.Length + " ", StringComparison.Ordinal);
    }

    // Whether [file], a line of the sentinel, is the app's own EXE.
    private static bool IsApp(string file)
    {
        return string.Equals(NameIn(file), AppExe, StringComparison.OrdinalIgnoreCase);
    }

    // The name in [file], a line of the sentinel.
    private static string NameIn(string file)
    {
        return file.Substring(file.IndexOf(' ') + 1);
    }

    // The app, from the ZIP after the marker, into [workDir], which exists.
    // With [keepWhole] files already there at their size are left alone;
    // without, only when they cannot be written, as a copy of the app that is
    // running holds them. The answer is what the sentinel lists, and [failure]
    // why the first file that is not there could not be written. Throws when the
    // download is damaged or the disk is full: only the user can help that.
    private static List<string> ExtractApp(string selfPath, string workDir, bool keepWhole, out Exception failure)
    {
        failure = null;
        List<string> files = new List<string>();
        using (FileStream payload = CreatePayload(workDir))
        {
            WritePayload(selfPath, payload);
            foreach (ZipArchiveEntry entry in new ZipArchive(payload).Entries)
            {
                string path = Path.Combine(workDir, entry.FullName);
                if (entry.Name.Length == 0)
                {
                    Directory.CreateDirectory(path);
                    continue;
                }
                string file = entry.Length + " " + entry.FullName;
                files.Add(file);
                if (keepWhole && IsWhole(workDir, file))
                {
                    continue;
                }
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(path));
                    entry.ExtractToFile(path, true);
                }
                catch (Exception ex)
                {
                    if (IsWhole(workDir, file))
                    {
                        continue;
                    }
                    DeletePartial(path);
                    if (ex is InvalidDataException || ex.HResult == DiskFull)
                    {
                        throw;
                    }
                    failure = failure ?? ex;
                }
            }
        }
        return files;
    }

    // Half a setup would be offered as an install, and the install would
    // then fail.
    private static void DeletePartial(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception)
        {
            // Held by whatever kept it from being written.
        }
    }

    // Windows removes it once it is closed, also when this process is killed.
    private static FileStream CreatePayload(string workDir)
    {
        return new FileStream(
            Path.Combine(workDir, PayloadFile), FileMode.Create, FileAccess.ReadWrite, FileShare.None, 4096, FileOptions.DeleteOnClose);
    }

    // Copies the ZIP after the marker into [payload], streaming: the
    // download is tens of megabytes, and the stub needs only its first few to
    // find the marker.
    private static void WritePayload(string selfPath, Stream payload)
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
            input.CopyTo(payload);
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
