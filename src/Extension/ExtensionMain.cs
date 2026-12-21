// BveResourceBridge BveEX extension — production glue around BridgeLoaderCore.
//
// Placement (docs/field-extension.md):
//   <BveEx>\2.0\Extensions\BveResourceBridge.Extension.dll   <- this assembly ONLY at top level
//   <payload dir>\BveResourceBridge.x86.dll                  <- bridge client (renamed d3d9.dll)
//   <payload dir>\.trex\NvRemixBridge.exe                    <- x64 server (must sit beside client)
//   <payload dir>\.trex\bridge.conf                          <- optional defaults
//   <payload dir>\package.txt                                <- runtime manifest (PairId + SHA-256)
//   %LOCALAPPDATA%\BveResourceBridge\config.txt              <- explicit enable (normally OFF)
//
// Why the native pair lives OUTSIDE the Extensions tree: BveEX scans the Extensions
// directory recursively and calls Assembly.LoadFrom on every *.dll found
// (PluginSourceSet.FromDirectory.cs:18-19); a native DLL there would enter the
// plugin-load error path. The extension locates the payload only through the
// explicit config file, which also identifies the exact pair via PairId.
//
// Timing: the extension constructor runs
// inside the Harmony prefix of MainForm.CreateDirectXDevices, before the first
// SlimDX Direct3DCreate9 — the only safe point to LoadLibrary the client.
//
// Failure policy: the constructor never throws (a ctor exception becomes a BveEX
// plugin-load error and can disturb BVE startup). Every outcome of the supported
// 5.8 x86 path — including the normally-off state — is written to
// %LOCALAPPDATA%\BveResourceBridge\logs so the test can judge enablement from logs.
//
// BVE6-neutral gate: the legacy bridge path runs ONLY for BVE 5.8 in a 32-bit
// process. Every other environment (BVE 6, 5.7/5.9, 7.x, unknown/failed version
// lookup, App not initialized) is load-only: the ctor returns BEFORE any log
// creation, config read, native DLL load, server launch or settings change, and
// never throws. Description reports the BVE6 notice when BveVersion.Major==6.
using System;
using System.IO;
using System.Text;

using BveEx.PluginHost;
using BveEx.PluginHost.Plugins;
using BveEx.PluginHost.Plugins.Extensions;

namespace BveResourceBridge.Extension
{
    [Plugin(PluginType.Extension)]
    [HideExtensionMain]
    public class ExtensionMain : AssemblyPluginBase, IExtension
    {
        // Non-zero only after a successful load. Intentionally NEVER freed:
        // proxy COM objects (Device/SwapChain/Surface) point into the client DLL;
        // FreeLibrary while they live is undefined behavior.
        // Process-exit DLL_PROCESS_DETACH terminates the x64 server correctly.
        private IntPtr clientHandle = IntPtr.Zero;

        // Set once in the ctor (before any side effect) when BveVersion.Major==6;
        // drives the Description override. False on every other/inert environment.
        private readonly bool bve6;

        // Lazy: evaluated ONLY on the supported 5.8 x86 path, after the gate below.
        private static string BridgeRoot
        {
            get
            {
                return Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "BveResourceBridge");
            }
        }

        public ExtensionMain(PluginBuilder builder) : base(builder)
        {
            // Gate: fetch the environment ONCE, before any log/config/native access.
            // Lookup failure → inert (do nothing); never reaches the catch below.
            Version bveVersion;
            try
            {
                App app = App.Instance;
                bveVersion = (app != null) ? app.BveVersion : null;
                bve6 = (bveVersion != null && bveVersion.Major == 6);
            }
            catch
            {
                return;
            }
            if (!(bveVersion != null && bveVersion.Major == 5 && bveVersion.Minor == 8 && IntPtr.Size == 4))
                return; // unsupported environment: load-only, no side effects

            BridgeLoaderResult result = null;
            try
            {
                BridgeLoaderOptions options = new BridgeLoaderOptions();
                options.ExpectedExeModuleName = "BveTs.exe";
                options.ExpectedBveVersion = bveVersion;
                options.ConfigFilePath = Path.Combine(BridgeRoot, "config.txt");
                options.LogDirectory = Path.Combine(BridgeRoot, "logs");

                ExtensionLog log = new ExtensionLog(options.LogDirectory);
                log.WriteLine("[ExtensionMain] ctor start bveEx=" +
                    (App.Instance != null && App.Instance.BveExVersion != null ? App.Instance.BveExVersion.ToString() : "<unknown>") +
                    " location=" + Location);

                result = BridgeLoaderCore.Run(options, log.WriteLine);
                clientHandle = result.ClientHandle;

                log.WriteLine("[ExtensionMain] final status=" + result.Status +
                    " handle=0x" + result.ClientHandle.ToInt64().ToString("X"));
            }
            catch (Exception ex)
            {
                // Best-effort: never propagate out of the constructor.
                TryWriteFallbackLog(ex, result);
            }
        }

        public override void Tick(TimeSpan elapsed)
        {
            // No per-frame work. The handle is kept for the process lifetime.
        }

        // BVE 6 notice: "BVE6\u3067\u306F\u4E0D\u8981\u306E\u305F\u3081\u52D5\u4F5C\u3057\u307E\u305B\u3093"
        // (Unicode escapes keep the literal independent of the compiler codepage).
        public override string Description
        {
            get { return bve6 ? "BVE6\u3067\u306F\u4E0D\u8981\u306E\u305F\u3081\u52D5\u4F5C\u3057\u307E\u305B\u3093" : base.Description; }
        }

        public override void Dispose()
        {
            // No FreeLibrary (see field comment above). The bridge detaches and the
            // server terminates correctly on process exit (DLL_PROCESS_DETACH).
        }

        private static void TryWriteFallbackLog(Exception ex, BridgeLoaderResult result)
        {
            try
            {
                string logDir = Path.Combine(BridgeRoot, "logs");
                Directory.CreateDirectory(logDir);
                string path = Path.Combine(logDir, "extension-" + DateTime.Now.ToString("yyyyMMdd") + ".log");
                StringBuilder sb = new StringBuilder();
                sb.AppendLine("[" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "] [ExtensionMain] ctor exception (swallowed to avoid BveEX plugin-load failure):");
                sb.AppendLine(ex.ToString());
                if (result != null)
                    sb.AppendLine("[ExtensionMain] last status=" + result.Status);
                File.AppendAllText(path, sb.ToString(), Encoding.UTF8);
            }
            catch
            {
                // Nothing else we can do; BVE must keep running normally.
            }
        }
    }

    // Append-only log under the dedicated LocalAppData directory (never CWD).
    internal sealed class ExtensionLog
    {
        private readonly string directory;
        private readonly object sync = new object();

        public ExtensionLog(string directory)
        {
            this.directory = directory;
        }

        public void WriteLine(string line)
        {
            try
            {
                lock (sync)
                {
                    Directory.CreateDirectory(directory);
                    string path = Path.Combine(directory, "extension-" + DateTime.Now.ToString("yyyyMMdd") + ".log");
                    File.AppendAllText(path, "[" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "] " + line + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch
            {
                // Logging must never break the host process.
            }
        }
    }
}