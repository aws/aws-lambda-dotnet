#nullable enable
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace IntegrationTests.Helpers
{
    public static class CommandLineWrapper
    {
        public static async Task RunAsync(string command, string workingDirectory = "", bool redirectIo = true, CancellationToken cancelToken = default)
        {
            var processStartInfo = new ProcessStartInfo
            {
                FileName = GetSystemShell(),
                Arguments = RuntimeInformation.IsOSPlatform(OSPlatform.Windows) ? $"/c {command}" : $"-c \"{command}\"",

                RedirectStandardInput = redirectIo,
                RedirectStandardOutput = redirectIo,
                RedirectStandardError = redirectIo,
                UseShellExecute = false,
                CreateNoWindow = redirectIo,
                WorkingDirectory = workingDirectory
            };

            // Build commands run by the child (dotnet restore, dotnet lambda deploy-serverless) can leave
            // MSBuild worker nodes and build servers running after the command exits. Those processes
            // inherit the redirected stdout/stderr pipes, and WaitForExitAsync does not return until the
            // pipes close, so the caller would block for the ~15 minute idle lifetime of the nodes.
            processStartInfo.Environment["MSBUILDDISABLENODEREUSE"] = "1";
            processStartInfo.Environment["DOTNET_CLI_USE_MSBUILD_SERVER"] = "0";

            var process = Process.Start(processStartInfo);
            if (null == process)
                throw new Exception("Process.Start failed to return a non-null process");

            var sb = new StringBuilder();
            DataReceivedEventHandler callback = (object sender, DataReceivedEventArgs e) =>
            {
                sb.AppendLine(e.Data);
                Console.WriteLine(e.Data);
            };

            if (redirectIo)
            {
                process.OutputDataReceived += callback;
                process.ErrorDataReceived += callback;

                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
            }

            await process.WaitForExitAsync(cancelToken);
            var log = sb.ToString();

            if (process.ExitCode != 0)
            {
                throw new Exception(
                    $"Command '{command}' exited with code {process.ExitCode}.{Environment.NewLine}" +
                    $"Output:{Environment.NewLine}{log}");
            }
        }

        private static string GetSystemShell()
        {
            if (TryGetEnvironmentVariable("COMSPEC", out var comspec))
                return comspec!;

            if (TryGetEnvironmentVariable("SHELL", out var shell))
                return shell!;

            // fall back to defaults
            return RuntimeInformation.IsOSPlatform(OSPlatform.Windows) ? "cmd.exe" : "/bin/sh";
        }

        private static bool TryGetEnvironmentVariable(string variable, out string? value)
        {
            value = Environment.GetEnvironmentVariable(variable);

            return !string.IsNullOrEmpty(value);
        }
    }
}
