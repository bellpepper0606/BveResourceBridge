// Ref58Glue.cs — SELF-AUTHORED independent reference for the legacy BVE 5.8 x86 behavior.
//
// Purpose: provide an independent behavioural reference for the legacy 5.8 x86 path so the
// current extension (test58) can be compared against it WITHOUT using any restored /
// reconstructed-original source and WITHOUT a current-vs-current comparison.
//
// This is a minimal glue written from the documented legacy behaviour spec: on a BVE 5.8 x86
// host it calls the PUBLIC BridgeLoaderCore (src/Extension/BridgeLoaderCore.cs, compiled
// unchanged) and writes the SAME log lines / format as the production extension's legacy path:
//   "[ExtensionMain] ctor start bveEx=<BveExVersion> location=<Location>"
//   <BridgeLoaderCore detail lines via the log callback>
//   "[ExtensionMain] final status=<Status> handle=0x<handle>"
// with the same "[yyyy-MM-dd HH:mm:ss.fff] " timestamp prefix and UTF-8 append behaviour.
//
// It deliberately does NOT contain the BVE6 gate / bve6 flag / Description override (those are
// post-change additions); it represents the pre-change 5.8 behaviour. BridgeRoot reads env
// BVE6N_LAPP directly (no fallback to the real user profile).
//
// Compiled into BveResourceBridge.Extension.ref58.dll (reference for scenarios L02/L04).
using System;
using System.IO;
using System.Text;
using BveEx.PluginHost;
using BveEx.PluginHost.Plugins;
using BveEx.PluginHost.Plugins.Extensions;

namespace BveResourceBridge.Extension
{
    // Independent reference: same official plugin API surface as the production extension
    // (AssemblyPluginBase + IExtension + the plugin attributes) so the base description resolves
    // from the SAME src/Extension/AssemblyInfo.cs (compiled into this reference too). It does NOT
    // contain the BVE6 gate / bve6 flag / Description override (post-change additions); it
    // represents the pre-change 5.8 behaviour.
    [Plugin(PluginType.Extension)]
    [HideExtensionMain]
    public sealed class ExtensionMain : AssemblyPluginBase, IExtension
    {
        // Lazy: evaluated ONLY on the supported 5.8 x86 path. Reads the redirected dummy root
        // from env BVE6N_LAPP; NO fallback to LocalApplicationData.
        private static string BridgeRoot
        {
            get
            {
                return Path.Combine(
                    Environment.GetEnvironmentVariable("BVE6N_LAPP"),
                    "BveResourceBridge");
            }
        }

        public ExtensionMain(PluginBuilder builder) : base(builder)
        {
            Version bveVersion;
            try
            {
                App app = App.Instance;
                bveVersion = (app != null) ? app.BveVersion : null;
            }
            catch
            {
                return;
            }
            // Legacy 5.8 x86 path only (inert elsewhere).
            if (!(bveVersion != null && bveVersion.Major == 5 && bveVersion.Minor == 8 && IntPtr.Size == 4))
                return;

            BridgeLoaderResult result = null;
            try
            {
                BridgeLoaderOptions options = new BridgeLoaderOptions();
                options.ExpectedExeModuleName = "BveTs.exe";
                options.ExpectedBveVersion = bveVersion;
                options.ConfigFilePath = Path.Combine(BridgeRoot, "config.txt");
                options.LogDirectory = Path.Combine(BridgeRoot, "logs");

                Ref58Log log = new Ref58Log(options.LogDirectory);
                log.WriteLine("[ExtensionMain] ctor start bveEx=" +
                    (App.Instance != null && App.Instance.BveExVersion != null ? App.Instance.BveExVersion.ToString() : "<unknown>") +
                    " location=" + Location);

                result = BridgeLoaderCore.Run(options, log.WriteLine);

                log.WriteLine("[ExtensionMain] final status=" + result.Status +
                    " handle=0x" + result.ClientHandle.ToInt64().ToString("X"));
            }
            catch
            {
                // Reference build: swallow, as the production path does.
            }
        }

        public override void Tick(TimeSpan elapsed) { }

        public override void Dispose() { }
    }

    // Minimal log writer reproducing the production ExtensionLog format exactly:
    // "[yyyy-MM-dd HH:mm:ss.fff] " + line, UTF-8, append, per-day file.
    internal sealed class Ref58Log
    {
        private readonly string directory;
        private readonly object sync = new object();

        public Ref58Log(string directory) { this.directory = directory; }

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
            catch { }
        }
    }
}