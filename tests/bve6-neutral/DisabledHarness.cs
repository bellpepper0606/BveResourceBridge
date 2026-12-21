// DisabledHarness.cs — minimal x86 console harness for the "normally off" (disabled) test.
//
// Self-authored for the public independent BVE6-neutral suite. This is NOT a port of the
// historical LoaderTest: it deliberately omits SlimDX, WinForms, image generation, live
// paths, and any native load. It compiles src/Extension/BridgeLoaderCore.cs UNCHANGED so
// the exact production loader code path is exercised, then verifies the "normally off"
// outcome: with no explicit-enable config present, BridgeLoaderCore.Run returns
// DisabledNoConfig, touches nothing, and loads no native module.
//
// Usage: DisabledHarness.exe <configPath> <logDir>
//   configPath : path to a NON-EXISTENT config file inside the isolated WorkDir
//                (the "empty isolated config": the config slot is intentionally absent).
//   logDir     : isolated log directory (process-local; never the real user profile).
//
// Output lines (parsed by the runner):
//   harness start config=... log=... bits=...
//   [loader] <loader log line>
//   harness status=<BridgeLoaderStatus>
//   harness clientHandle=0x0
//   check status-disabled-noconfig True|False
//   check config-absent True|False
//   check native-not-loaded True|False
//   RESULT PASS|FAIL
// Exit code: 0 = RESULT PASS, 1 = RESULT FAIL, 2 = usage error.
using System;
using System.Diagnostics;
using System.IO;
using BveResourceBridge;

static class DisabledHarness
{
    static int Main(string[] args)
    {
        if (args.Length < 2)
        {
            Console.WriteLine("usage: DisabledHarness.exe <configPath> <logDir>");
            return 2;
        }

        string configPath = Path.GetFullPath(args[0]);
        string logDir = Path.GetFullPath(args[1]);

        Console.WriteLine("harness start config=" + configPath + " log=" + logDir +
            " bits=" + (IntPtr.Size * 8) + " clr=" + Environment.Version);

        // Pre-Run guard: the "normally off" test REQUIRES the config to be absent. If a config
        // file already exists at configPath, STOP without running the loader (never touch it).
        if (File.Exists(configPath))
        {
            Console.WriteLine("harness status=ABORTED-CONFIG-EXISTS");
            Console.WriteLine("check config-absent False");
            Console.WriteLine("RESULT FAIL");
            return 1;
        }

        BridgeLoaderOptions options = new BridgeLoaderOptions();
        options.ExpectedExeModuleName = Process.GetCurrentProcess().MainModule.ModuleName;
        options.ExpectedBveVersion = new Version(5, 8, 0, 0);
        options.ConfigFilePath = configPath;   // intentionally absent -> DisabledNoConfig
        options.LogDirectory = logDir;

        BridgeLoaderResult result = BridgeLoaderCore.Run(options,
            delegate(string line) { Console.WriteLine("[loader] " + line); });

        Console.WriteLine("harness status=" + result.Status);
        Console.WriteLine("harness clientHandle=0x" + result.ClientHandle.ToInt64().ToString("X"));
        Console.WriteLine("harness logPathRedirected=" + result.LogPathRedirected);

        // --- checks ---
        bool statusOk = (result.Status == BridgeLoaderStatus.DisabledNoConfig);
        bool configAbsent = !File.Exists(configPath);

        // No native module may be loaded: not d3d9.dll, not our bridge client.
        bool nativeLoaded = false;
        string loadedNative = "<none>";
        foreach (ProcessModule m in Process.GetCurrentProcess().Modules)
        {
            string n = m.ModuleName.ToLowerInvariant();
            if (n == "d3d9.dll" || n == "bveresourcebridge.x86.dll")
            {
                nativeLoaded = true;
                loadedNative = m.ModuleName;
                break;
            }
        }
        bool nativeOk = !nativeLoaded;

        Console.WriteLine("check status-disabled-noconfig " + statusOk);
        Console.WriteLine("check config-absent " + configAbsent);
        Console.WriteLine("check native-not-loaded " + nativeOk + " loaded=" + loadedNative);

        bool pass = statusOk && configAbsent && nativeOk;
        Console.WriteLine("RESULT " + (pass ? "PASS" : "FAIL"));
        return pass ? 0 : 1;
    }
}